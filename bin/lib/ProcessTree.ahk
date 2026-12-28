/**
 * 进程树工具
 * 通过 Toolhelp32 枚举进程父子关系，定位窗口所属应用的根进程，并结束整棵进程树。
 */

/**
 * 受保护的进程名：这些进程可能是系统/桌面外壳自身，或共享宿主进程，
 * 绝对不能作为被杀进程树的根或子进程被结束。
 */
ProcessTreeProtectedNames() {
  static names := 0
  if !names {
    names := Map()
    for name in [
      "system", "smss.exe", "csrss.exe", "wininit.exe", "services.exe",
      "lsass.exe", "lsaiso.exe", "winlogon.exe", "svchost.exe", "fontdrvhost.exe",
      "dwm.exe", "explorer.exe", "sihost.exe", "taskhostw.exe", "taskhost.exe",
      "runtimebroker.exe", "applicationframehost.exe", "searchhost.exe",
      "searchapp.exe", "searchui.exe", "startmenuexperiencehost.exe",
      "shellexperiencehost.exe", "lockapp.exe", "textinputhost.exe",
      "ctfmon.exe", "conhost.exe", "registry", "memcompression",
      "secure system", "mykeymap.exe"
    ] {
      names[StrLower(name)] := true
    }
  }
  return names
}

ProcessTreeNormName(name) {
  return StrLower(Trim(name))
}

ProcessTreeNormPath(path) {
  return StrLower(Trim(path))
}

/**
 * 判断进程是否受保护。自身 PID 与自身可执行文件路径都受保护，
 * 避免 MyKeymap 以同一解释器/可执行文件启动的窗口误杀自身。
 */
ProcessTreeIsProtected(entry, selfPid := 0, selfPath := "") {
  name := ProcessTreeNormName(entry.name)
  if (name = "" || ProcessTreeProtectedNames().Has(name))
    return true
  if (selfPid && entry.pid = selfPid)
    return true
  if (selfPath != "") {
    path := ProcessTreeNormPath(entry.path)
    if (path != "" && path = ProcessTreeNormPath(selfPath))
      return true
  }
  return false
}

/**
 * 两个进程是否属于同一会话、同一用户。未知值（-1 / 空字符串）不参与比较。
 */
ProcessTreeSameIdentity(a, b) {
  if (a.session >= 0 && b.session >= 0 && a.session != b.session)
    return false
  if (a.user != "" && b.user != "" && a.user != b.user)
    return false
  return true
}

/**
 * 有效的父子边：创建时间不能倒挂（防 PID 复用），且会话/用户一致。
 */
ProcessTreeEdgeValid(parent, child) {
  if (parent.creationTime > 0 && child.creationTime > 0 && parent.creationTime > child.creationTime)
    return false
  return ProcessTreeSameIdentity(parent, child)
}

ProcessTreeBuildNodes(entries) {
  nodes := Map()
  for entry in entries {
    if (!entry.pid)
      continue
    nodes[entry.pid] := {entry: entry, children: []}
  }
  for entry in entries {
    if (!entry.pid || !entry.ppid || entry.pid = entry.ppid)
      continue
    if !nodes.Has(entry.ppid)
      continue
    parentNode := nodes[entry.ppid]
    if ProcessTreeEdgeValid(parentNode.entry, entry)
      parentNode.children.Push(entry.pid)
  }
  return nodes
}

ProcessTreePathInfo(path) {
  p := Trim(path, " `"")
  if (SubStr(p, 1, 4) = "\\?\")
    p := SubStr(p, 5)
  if (p = "")
    return {path: "", dir: "", exe: "", stem: ""}
  SplitPath(p, &name, &dir, &ext, &nameNoExt)
  dir := RTrim(dir, "\")
  return {path: StrLower(p), dir: StrLower(dir), exe: StrLower(name), stem: StrLower(nameNoExt)}
}

ProcessTreeWindowsDir() {
  static winDir := ""
  static init := false
  if !init {
    init := true
    root := EnvGet("SystemRoot")
    if (root = "")
      root := EnvGet("WinDir")
    winDir := StrLower(RTrim(root, "\"))
  }
  return winDir
}

ProcessTreeIsSystemDir(dir) {
  if (dir = "")
    return false
  winDir := ProcessTreeWindowsDir()
  if (winDir = "")
    return false
  return dir = winDir || SubStr(dir, 1, StrLen(winDir) + 1) = winDir "\"
}

ProcessTreeIsDriveRootDir(dir) {
  if (dir = "")
    return false
  return RegExMatch(dir, "^[a-z]:\\?$") > 0
}

/**
 * 返回 childDir 相对 parentDir 的目录层级；不是其子目录时返回 -1。
 * 例：C:\App 与 C:\App\bin -> 1；C:\App 与 C:\App\bin\x64 -> 2。
 */
ProcessTreeDirDepthBelow(parentDir, childDir) {
  if (parentDir = "" || childDir = "")
    return -1
  if (parentDir = childDir)
    return 0
  prefix := parentDir "\"
  if (SubStr(childDir, 1, StrLen(prefix)) != prefix)
    return -1
  rel := SubStr(childDir, StrLen(prefix) + 1)
  if (rel = "")
    return 0
  return StrLen(RegExReplace(rel, "[^\\]+", "")) + 1
}

ProcessTreeDirContains(parentDir, childDir) {
  if (parentDir = "" || childDir = "")
    return false
  if (parentDir = childDir)
    return true
  prefix := parentDir "\"
  return SubStr(childDir, 1, StrLen(prefix)) = prefix
}

/**
 * 判断从子进程向上走到父进程时，父进程是否仍属于同一应用。
 * 通用规则：
 * 1) 同名可执行文件；
 * 2) 同一非系统安装目录（盘符根目录除外仅用于目录祖先判断）；
 * 3) 父程序所在目录是子程序目录的祖先，且子目录在两层以内
 *    （如 App\App.exe -> App\bin\help.exe，helper 名字无需带父程序前缀）；
 * 4) 更深层子目录时，子程序名以父程序名（去扩展名，至少 3 字符）为前缀
 *    （如 steam.exe -> bin\cef\...\steamwebhelper.exe）。
 * 系统目录、未知路径、盘符根目录作为父目录时不会因规则 3 归并；
 * 同时仍由 ProcessTreeFindRoot 做受保护进程/会话用户/创建时间/成环检查。
 */
ProcessTreeMayClimbToParent(parent, child) {
  pp := ProcessTreePathInfo(parent.path)
  cp := ProcessTreePathInfo(child.path)
  if (pp.exe = "" || cp.exe = "")
    return false
  if (pp.dir != "" && ProcessTreeIsSystemDir(pp.dir))
    return false
  if (pp.exe = cp.exe)
    return true
  if (pp.dir != "" && pp.dir = cp.dir)
    return !ProcessTreeIsSystemDir(pp.dir)
  if (pp.dir = "" || ProcessTreeIsDriveRootDir(pp.dir))
    return false
  depth := ProcessTreeDirDepthBelow(pp.dir, cp.dir)
  if (depth < 1)
    return false
  if (depth <= 2)
    return true
  if (StrLen(pp.stem) >= 3 && SubStr(cp.stem, 1, StrLen(pp.stem)) = pp.stem)
    return true
  return false
}

/**
 * 从起始 PID 沿父链向上定位应用根进程。遇到受保护进程、父进程缺失、
 * 父子关系校验失败（PID 复用/会话或用户不同）、父进程不属于同一应用或环时停止。
 */
ProcessTreeFindRoot(entries, startPid, selfPid := 0, selfPath := "") {
  nodes := ProcessTreeBuildNodes(entries)
  node := nodes.Get(startPid, "")
  if (!node || ProcessTreeIsProtected(node.entry, selfPid, selfPath))
    return 0
  visited := Map()
  current := node
  loop 64 {
    pid := current.entry.pid
    if visited.Has(pid)
      break
    visited[pid] := true
    parentPid := current.entry.ppid
    if (!parentPid || parentPid = pid)
      break
    parentNode := nodes.Get(parentPid, "")
    if !parentNode
      break
    if !ProcessTreeEdgeValid(parentNode.entry, current.entry)
      break
    if ProcessTreeIsProtected(parentNode.entry, selfPid, selfPath)
      break
    if visited.Has(parentPid)
      break
    if !ProcessTreeMayClimbToParent(parentNode.entry, current.entry)
      break
    current := parentNode
  }
  return current.entry.pid
}

/**
 * 收集根进程及其全部后代（广度优先，根在最前）。受保护进程及其子树会被跳过。
 */
ProcessTreeCollect(entries, rootPid, selfPid := 0, selfPath := "") {
  nodes := ProcessTreeBuildNodes(entries)
  rootNode := nodes.Get(rootPid, "")
  if (!rootNode || ProcessTreeIsProtected(rootNode.entry, selfPid, selfPath))
    return []
  rootEntry := rootNode.entry
  result := [rootPid]
  visited := Map()
  visited[rootPid] := true
  i := 1
  while (i <= result.Length) {
    pid := result[i]
    i += 1
    node := nodes.Get(pid, "")
    if !node
      continue
    for childPid in node.children {
      if visited.Has(childPid)
        continue
      childNode := nodes.Get(childPid, "")
      if !childNode
        continue
      if ProcessTreeIsProtected(childNode.entry, selfPid, selfPath)
        continue
      if !ProcessTreeSameIdentity(rootEntry, childNode.entry)
        continue
      visited[childPid] := true
      result.Push(childPid)
    }
  }
  return result
}

/**
 * 找出在主程序被结束之后重新拉起的新进程：
 * - 精确匹配根可执行路径以及原进程树中被结束的其他应用 exe 路径（含子目录 helper）；
 * - 或新出现在根应用目录内（非系统目录/非盘符根目录）且可执行文件名与原树中的
 *   应用 exe 同名的进程（避免同一目录下其他应用被误杀）；
 * 只匹配创建时间不早于 sinceTime，并按根进程的会话/用户校验身份，
 * 从而避免误伤操作前已存在的其他实例或跨会话进程。
 * 调用方（KillAppCore）传入 rootSession/rootUser；两者均未知时不会启用目录级匹配。
 */
ProcessTreeMatchRespawn(entries, rootPath, sinceTime, selfPid := 0, selfPath := "", extraPaths := "", rootDir := "", rootSession := -1, rootUser := "") {
  matches := []
  normRoot := ProcessTreeNormPath(rootPath)
  if (normRoot = "" || sinceTime <= 0)
    return matches
  pathSet := Map()
  pathSet[normRoot] := true
  nameSet := Map()
  rootExe := ProcessTreePathInfo(normRoot).exe
  if (rootExe != "")
    nameSet[rootExe] := true
  if IsObject(extraPaths) {
    for p in extraPaths {
      np := ProcessTreeNormPath(p)
      if (np != "") {
        pathSet[np] := true
        exe := ProcessTreePathInfo(np).exe
        if (exe != "")
          nameSet[exe] := true
      }
    }
  }
  normDir := ProcessTreeNormPath(rootDir)
  dirScope := (normDir != "" && !ProcessTreeIsSystemDir(normDir) && !ProcessTreeIsDriveRootDir(normDir))
  if (dirScope && rootSession < 0 && rootUser = "")
    dirScope := false
  for entry in entries {
    if (!entry.pid)
      continue
    if (entry.creationTime <= 0 || entry.creationTime < sinceTime)
      continue
    if (ProcessTreeIsProtected(entry, selfPid, selfPath))
      continue
    if (rootSession >= 0 && entry.session != rootSession)
      continue
    if (rootUser != "" && entry.user != rootUser)
      continue
    ep := ProcessTreeNormPath(entry.path)
    if (ep = "")
      continue
    exact := pathSet.Has(ep)
    inDir := false
    if (!exact && dirScope) {
      info := ProcessTreePathInfo(entry.path)
      inDir := nameSet.Has(info.exe) && ProcessTreeDirContains(normDir, info.dir)
    }
    if (!exact && !inDir)
      continue
    matches.Push(entry.pid)
  }
  return matches
}

ProcessTreeGetHandlePath(hProc) {
  buf := Buffer(65536, 0)
  size := 32768
  ok := DllCall("Kernel32\QueryFullProcessImageNameW", "Ptr", hProc, "UInt", 0, "Ptr", buf.Ptr, "UInt*", &size, "Int")
  if !ok
    return ""
  return StrGet(buf.Ptr, "UTF-16")
}

ProcessTreeGetHandleCreationTime(hProc) {
  creation := 0
  exitTime := 0
  kernelTime := 0
  userTime := 0
  ok := DllCall("Kernel32\GetProcessTimes", "Ptr", hProc, "Int64*", &creation, "Int64*", &exitTime, "Int64*", &kernelTime, "Int64*", &userTime, "Int")
  if !ok
    return 0
  return creation
}

ProcessTreeGetHandleUserSid(hProc) {
  hTok := 0
  if !DllCall("Advapi32\OpenProcessToken", "Ptr", hProc, "UInt", 0x0008, "Ptr*", &hTok, "Int")
    return ""
  try {
    sz := 0
    DllCall("Advapi32\GetTokenInformation", "Ptr", hTok, "Int", 1, "Ptr", 0, "UInt", 0, "UInt*", &sz)
    if (sz = 0)
      return ""
    buf := Buffer(sz, 0)
    if !DllCall("Advapi32\GetTokenInformation", "Ptr", hTok, "Int", 1, "Ptr", buf.Ptr, "UInt", sz, "UInt*", &sz, "Int")
      return ""
    sidPtr := NumGet(buf.Ptr, 0, "Ptr")
    if !sidPtr
      return ""
    strPtr := 0
    if !DllCall("Advapi32\ConvertSidToStringSidW", "Ptr", sidPtr, "Ptr*", &strPtr, "Int")
      return ""
    try {
      return StrGet(strPtr, "UTF-16")
    } finally {
      DllCall("Kernel32\LocalFree", "Ptr", strPtr)
    }
  } finally {
    DllCall("Kernel32\CloseHandle", "Ptr", hTok)
  }
}

ProcessTreeNowFileTime() {
  ft := 0
  DllCall("Kernel32\GetSystemTimeAsFileTime", "Int64*", &ft)
  return ft
}

ProcessTreeReadProcess(pid, ppid, name) {
  path := ""
  creationTime := 0
  user := ""
  hProc := DllCall("Kernel32\OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", pid, "Ptr")
  if hProc {
    try {
      creationTime := ProcessTreeGetHandleCreationTime(hProc)
      path := ProcessTreeGetHandlePath(hProc)
      user := ProcessTreeGetHandleUserSid(hProc)
    } finally {
      DllCall("Kernel32\CloseHandle", "Ptr", hProc)
    }
  }
  session := -1
  if !DllCall("Kernel32\ProcessIdToSessionId", "UInt", pid, "UInt*", &session, "Int")
    session := -1
  return {pid: pid, ppid: ppid, name: name, path: path, creationTime: creationTime, session: session, user: user}
}

ProcessTreeSnapshot() {
  entries := []
  hSnap := DllCall("Kernel32\CreateToolhelp32Snapshot", "UInt", 0x2, "UInt", 0, "Ptr")
  if (!hSnap || hSnap = -1)
    return entries
  try {
    is64 := (A_PtrSize = 8)
    entrySize := is64 ? 568 : 556
    ppidOffset := is64 ? 32 : 24
    nameOffset := is64 ? 44 : 36
    buf := Buffer(entrySize, 0)
    NumPut("UInt", entrySize, buf.Ptr, 0)
    ok := DllCall("Kernel32\Process32FirstW", "Ptr", hSnap, "Ptr", buf.Ptr, "Int")
    while ok {
      pid := NumGet(buf.Ptr, 8, "UInt")
      ppid := NumGet(buf.Ptr, ppidOffset, "UInt")
      name := StrGet(buf.Ptr + nameOffset, 260, "UTF-16")
      if (pid)
        entries.Push(ProcessTreeReadProcess(pid, ppid, name))
      ok := DllCall("Kernel32\Process32NextW", "Ptr", hSnap, "Ptr", buf.Ptr, "Int")
    }
  } finally {
    DllCall("Kernel32\CloseHandle", "Ptr", hSnap)
  }
  return entries
}

ProcessTreeSelfInfo() {
  static info := 0
  if !info {
    selfPid := DllCall("Kernel32\GetCurrentProcessId", "UInt")
    selfPath := ""
    hProc := DllCall("Kernel32\OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", selfPid, "Ptr")
    if hProc {
      try {
        selfPath := ProcessTreeNormPath(ProcessTreeGetHandlePath(hProc))
      } finally {
        DllCall("Kernel32\CloseHandle", "Ptr", hProc)
      }
    }
    info := {pid: selfPid, path: selfPath}
  }
  return info
}

/**
 * 结束 pids 列表中的进程（调用方保证已按根先、子进程后排序）。
 * 先打开并校验全部句柄（创建时间/路径与快照一致）再终止，防 PID 复用误杀；
 * 无权限或已退出的进程跳过，不抛出异常。
 */
ProcessTreeTerminate(entries, pids, selfPid, selfPath) {
  byPid := Map()
  for entry in entries {
    if (entry.pid)
      byPid[entry.pid] := entry
  }
  prepared := []
  killedPids := []
  killed := 0
  failed := 0
  try {
    for pid in pids {
      entry := byPid.Get(pid, "")
      if !entry
        continue
      if ProcessTreeIsProtected(entry, selfPid, selfPath)
        continue
      hProc := DllCall("Kernel32\OpenProcess", "UInt", 0x1001, "Int", 0, "UInt", pid, "Ptr")
      if !hProc {
        failed += 1
        continue
      }
      keep := false
      try {
        creation := ProcessTreeGetHandleCreationTime(hProc)
        pathNow := ProcessTreeNormPath(ProcessTreeGetHandlePath(hProc))
        snapshotPath := ProcessTreeNormPath(entry.path)
        keep := (entry.creationTime > 0 && creation > 0 && creation = entry.creationTime)
        if (keep && snapshotPath != "")
          keep := (pathNow != "" && pathNow = snapshotPath)
        if (keep) {
          prepared.Push({pid: pid, h: hProc})
          hProc := 0
        }
      } finally {
        if hProc
          DllCall("Kernel32\CloseHandle", "Ptr", hProc)
      }
      if !keep
        failed += 1
    }
    for item in prepared {
      if item.h {
        if DllCall("Kernel32\TerminateProcess", "Ptr", item.h, "UInt", 1, "Int") {
          killed += 1
          killedPids.Push(item.pid)
        } else
          failed += 1
        DllCall("Kernel32\CloseHandle", "Ptr", item.h)
        item.h := 0
      }
    }
  } finally {
    for item in prepared {
      if item.h {
        DllCall("Kernel32\CloseHandle", "Ptr", item.h)
        item.h := 0
      }
    }
  }
  return {killed: killed, failed: failed, killedPids: killedPids}
}

ProcessTreeKillRespawn(rootPath, sinceTime, extraPaths := "", rootDir := "", rootSession := -1, rootUser := "") {
  try {
    normPath := ProcessTreeNormPath(rootPath)
    if (normPath = "" || sinceTime <= 0)
      return 0
    if (rootSession < 0 && rootUser = "")
      return 0
    self := ProcessTreeSelfInfo()
    entries := ProcessTreeSnapshot()
    matches := ProcessTreeMatchRespawn(entries, normPath, sinceTime, self.pid, self.path, extraPaths, rootDir, rootSession, rootUser)
    if !matches.Length
      return 0
    allPids := []
    seen := Map()
    for pid in matches {
      pids := ProcessTreeCollect(entries, pid, self.pid, self.path)
      for p in pids {
        if !seen.Has(p) {
          seen[p] := true
          allPids.Push(p)
        }
      }
    }
    if !allPids.Length
      return 0
    return ProcessTreeTerminate(entries, allPids, self.pid, self.path).killed
  } catch {
    return 0
  }
}

/**
 * 异步复查被重新拉起的进程。默认 6 次 × 500ms，覆盖约 3 秒；
 * 不 Sleep 热键线程。rootSession/rootUser 必填其一，用于匹配时校验会话/用户。
 */
ProcessTreeScheduleRespawn(rootPath, sinceTime, passes := 6, delay := 500, extraPaths := "", rootDir := "", rootSession := -1, rootUser := "") {
  if (rootPath = "" || sinceTime <= 0 || passes <= 0 || delay <= 0)
    return
  if (rootSession < 0 && rootUser = "")
    return
  callback := () => ProcessTreeRespawnTick(rootPath, sinceTime, passes, delay, extraPaths, rootDir, rootSession, rootUser)
  SetTimer(callback, -delay)
}

ProcessTreeRespawnTick(rootPath, sinceTime, passes, delay, extraPaths, rootDir, rootSession, rootUser) {
  try {
    ProcessTreeKillRespawn(rootPath, sinceTime, extraPaths, rootDir, rootSession, rootUser)
  } catch {
  }
  if (passes > 1) {
    callback := () => ProcessTreeRespawnTick(rootPath, sinceTime, passes - 1, delay, extraPaths, rootDir, rootSession, rootUser)
    SetTimer(callback, -delay)
  }
}

ProcessTreeKillAppCore(startPid) {
  if (!startPid)
    return {ok: false, reason: "invalid-pid", killed: 0, failed: 0, total: 0, root: 0, rootPath: ""}
  since := ProcessTreeNowFileTime()
  self := ProcessTreeSelfInfo()
  entries := ProcessTreeSnapshot()
  rootPid := ProcessTreeFindRoot(entries, startPid, self.pid, self.path)
  if !rootPid
    return {ok: false, reason: "protected-or-missing", killed: 0, failed: 0, total: 0, root: 0, rootPath: ""}
  pids := ProcessTreeCollect(entries, rootPid, self.pid, self.path)
  if !pids.Length
    return {ok: false, reason: "empty-tree", killed: 0, failed: 0, total: 0, root: rootPid, rootPath: ""}
  byPid := Map()
  for entry in entries {
    if (entry.pid)
      byPid[entry.pid] := entry
  }
  rootEntry := byPid.Get(rootPid, "")
  if !rootEntry
    return {ok: false, reason: "missing-root", killed: 0, failed: 0, total: 0, root: rootPid, rootPath: ""}
  rootPath := ProcessTreeNormPath(rootEntry.path)
  res := ProcessTreeTerminate(entries, pids, self.pid, self.path)
  if (res.killed > 0 && rootPath != "") {
    extraPaths := []
    seenPath := Map()
    for killedPid in res.killedPids {
      entry := byPid.Get(killedPid, "")
      if (!entry || entry.path = "")
        continue
      info := ProcessTreePathInfo(entry.path)
      if (info.dir = "" || ProcessTreeIsSystemDir(info.dir))
        continue
      if ProcessTreeIsProtected(entry, self.pid, self.path)
        continue
      if !seenPath.Has(info.path) {
        seenPath[info.path] := true
        extraPaths.Push(info.path)
      }
    }
    rootInfo := ProcessTreePathInfo(rootEntry.path)
    ProcessTreeScheduleRespawn(rootPath, since, 6, 500, extraPaths, rootInfo.dir, rootEntry.session, rootEntry.user)
  }
  return {ok: res.killed > 0, reason: res.killed > 0 ? "killed" : "failed", killed: res.killed, failed: res.failed, total: pids.Length, root: rootPid, rootPath: rootPath}
}

/**
 * 结束 startPid 所在应用的整棵进程树。
 * @param {number} startPid 活动窗口所属进程 PID
 * @returns {object} {ok, reason, killed, failed, total, root, rootPath}
 */
ProcessTreeKillApp(startPid) {
  try {
    return ProcessTreeKillAppCore(startPid)
  } catch as e {
    return {ok: false, reason: "error: " e.Message, killed: 0, failed: 0, total: 0, root: 0, rootPath: ""}
  }
}
