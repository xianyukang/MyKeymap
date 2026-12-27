/**
 * 托盘菜单被点击
 * @param ItemName 
 * @param ItemPos 
 * @param MyMenu 
 */
TrayMenuHandler(ItemName, ItemPos, MyMenu) {
  switch ItemName {
    case Translation().menu_exit:
      MyKeymapExit()
    case Translation().menu_pause:
      MyKeymapToggleSuspend()
    case Translation().menu_reload:
      MyKeymapReload()
    case Translation().menu_settings:
      MyKeymapOpenSettings()
    case Translation().menu_window_spy:
      run("MyKeymap.exe /script bin\WindowSpy.ahk")
  }
}

/**
 * 退出程序
 * @param ExitReason 退出原因
 * @param ExitCode 传递给 Exit 或 ExitApp 的退出代码.
 */
MyKeymapExit(ExitReason?, ExitCode?) {
  ProcessClose("MyKeymap-CommandInput.exe")
  ; Bug2: 退出/重载前结束仍在途的异步 Shell helper 并删除临时请求文件
  try AsyncShellCleanupAll()
  ExitApp
}

/**
 * 暂停
 */
MyKeymapToggleSuspend() {
  fn() {
    Suspend(!A_IsSuspended)
    if (A_IsSuspended) {
      TraySetIcon("./bin/icons/logo2.ico")
      A_TrayMenu.Check(Translation().menu_pause)
      Tip(Translation().mykeymap_off, -500)
    } else {
      TraySetIcon("./bin/icons/logo.ico")
      A_TrayMenu.UnCheck(Translation().menu_pause)
      Tip(Translation().mykeymap_on, -500)
    }
  }

  if A_PriorKey == "RButton" {
    SetTimer(fn, -200)
    return
  }
  fn()
}

/**
 * 打开设置
 */
MyKeymapOpenSettings() {
  if (!WinExist("\bin\settings.exe")) {
    Run("./bin/settings.exe", "./bin")
  } else if (WinExist("MyKeymap Setting")) {
    WinActivate("MyKeymap Setting")
  } else {
    if WinExist("\bin\settings.exe") {
      WinClose
      WinWaitClose(, , 2)
    }
    Run("./bin/settings.exe", "./bin")
  }
}

/**
 * 重启程序
 */
MyKeymapReload() {
  Tip("Reload")
  Run("MyKeymap.exe")
}

/**
 * 获取当前程序名称
 * 自带的WinGetProcessName无法获取到uwp应用的名称
 * 来源：https://www.autohotkey.com/boards/viewtopic.php?style=7&t=112906
 * @returns {string} 
 */
GetProcessName() {
  return GetActiveProcess("name")
}

GetActiveProcess(type) {
  fn := (winTitle) => (WinGetProcessName(winTitle) == 'ApplicationFrameHost.exe')

  winTitle := "A"
  if fn(winTitle) {
    for hCtrl in WinGetControlsHwnd(winTitle)
      bool := fn(hCtrl)
    until !bool && winTitle := hCtrl
  }

  if type == "name" {
    return WinGetProcessName(winTitle)
  }
  if type == "id" {
    return WinGetPID(winTitle)
  }
  if type == "path" {
    return WinGetProcessPath(winTitle)
  }
}

/**
 * 从环境中补全程序的绝对路径
 * 来源: https://autohotkey.com/board/topic/20807-fileexist-in-path-environment/
 * @param target 程序路径 
 * @returns {string|any} 
 */
CompleteProgramPath(target) {
  ; 工作目录下的程序
  PathName := A_WorkingDir "\" target
  if FileExist(PathName)
    return PathName

  ; 本身便是绝对路径
  if FileExist(target)
    return target

  ; 从环境变量 PATH 中获取
  DosPath := EnvGet("PATH")
  loop parse DosPath, "`;" {
    if A_LoopField == ""
      continue

    if FileExist(A_LoopField "\" target)
      return A_LoopField "\" target
  }

  ; 从安装的程序中获取
  try {
    PathName := RegRead("HKLM", "SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\" target)
    if FileExist(PathName)
      return PathName
  }

  return target
}

; ============================================================================
; 异步 Shell 基础设施 (Bug2)
; 背景: explorer / 注册表重定向的自定义资源管理器无响应时, SHOpenFolderAndSelectItems
; 与 Shell.Application.ShellExecute 这类同步 Shell 调用会无限期阻塞 AHK 单线程的
; 热键线程。AHK 无法中断阻塞中的 DllCall/COM 调用, 所以真正的 Shell 调用必须放到
; 独立 helper 进程 (bin\AsyncShell.ahk): 主线程只写请求文件 + 非阻塞 Run helper,
; 再由 watchdog 定时检查: helper 正常退出就清理临时文件, 超过 8s 就结束 helper。
; ============================================================================

; 在途 helper 任务表: pid -> {pid, exeName, file, start}
AsyncShellJobs() {
  static jobs := Map()
  return jobs
}

; helper 解释器: 优先仓库自带的 bin\AutoHotkey64.exe (与 A_LineFile 同目录树上溯),
; 找不到时退回当前脚本解释器 A_AhkPath
AsyncShellInterpreter() {
  SplitPath(A_LineFile, , &libDir)
  candidate := libDir "\..\AutoHotkey64.exe"
  if FileExist(candidate)
    return candidate
  return A_AhkPath
}

; helper 脚本 bin\AsyncShell.ahk (相对 bin\lib\Functions.ahk 的 ..\)
AsyncShellHelperPath() {
  SplitPath(A_LineFile, , &libDir)
  return libDir "\..\AsyncShell.ahk"
}

; 把任意字符串编码成 UTF-8 字节的十六进制串, 用作请求文件字段值。
; 这样中文/空格/引号/换行/制表符都不会破坏请求文件格式和命令行引号规则。
HexEncode(str) {
  bytes := StrPut(str, "UTF-8")  ; 含结尾 null 字节
  buf := Buffer(bytes)
  StrPut(str, buf, "UTF-8")
  out := ""
  loop bytes - 1 {
    out .= Format("{:02X}", NumGet(buf, A_Index - 1, "UChar"))
  }
  return out
}

; 提交异步 Shell 请求并立即返回 pid。fields 为 Map(字段名 -> 字符串)。
; 写唯一临时请求文件 -> 非阻塞 Run helper -> 注册 watchdog; 全程不等待 Shell。
AsyncShellSubmit(mode, fields) {
  static seq := 0
  tmpDir := A_Temp "\MyKeymap_AsyncShell"
  if !DirExist(tmpDir)
    DirCreate(tmpDir)

  ; 唯一文件名: tick + 主进程 pid + 自增序号, 多次触发互不影响
  loop {
    seq += 1
    reqFile := tmpDir "\" A_TickCount "_" DllCall("GetCurrentProcessId", "UInt") "_" seq ".req"
    if !FileExist(reqFile)
      break
  }

  content := "mode=" HexEncode(mode) "`n"
  for key, val in fields
    content .= key "=" HexEncode(String(val)) "`n"
  f := FileOpen(reqFile, "w", "UTF-8-RAW")
  try {
    f.Write(content)
  } finally {
    f.Close()
  }

  exe := AsyncShellInterpreter()
  helper := AsyncShellHelperPath()
  ; Run 只创建进程不等待, 隐藏 helper 窗口; 路径全部加引号以支持空格
  try {
    Run('"' exe '" /script "' helper '" "' reqFile '"', , "Hide", &pid)
  } catch Error as e {
    ; 启动失败别留下临时文件
    try FileDelete(reqFile)
    throw e
  }

  SplitPath(exe, &exeName)
  jobs := AsyncShellJobs()
  jobs[pid] := { pid: pid, exeName: exeName, file: reqFile, start: A_TickCount }
  SetTimer(AsyncShellWatchdog, 500)
  return pid
}

; watchdog: 非阻塞轮询在途 helper。进程退出 -> 删请求文件; 超过 8s 仍存活 -> 结束进程并删文件
AsyncShellWatchdog() {
  static TIMEOUT_MS := 8000
  jobs := AsyncShellJobs()
  if !jobs.Count {
    SetTimer(AsyncShellWatchdog, 0)
    return
  }
  now := A_TickCount
  done := []
  for pid, job in jobs {
    ; PID 可能已被系统复用: 名字不一致就当作原 helper 已退出, 不误杀其它进程
    alive := false
    try alive := (ProcessGetName(pid) == job.exeName)
    if (alive && (now - job.start < TIMEOUT_MS))
      continue
    if (alive) {
      ; 超时: helper 卡在无响应的 Shell 调用里, 结束它防止僵尸进程堆积
      try ProcessClose(pid)
    }
    try FileDelete(job.file)
    done.Push(pid)
  }
  for pid in done
    jobs.Delete(pid)
  if !jobs.Count
    SetTimer(AsyncShellWatchdog, 0)
}

; 退出/重载时结束所有在途 helper 并清理临时文件
AsyncShellCleanupAll() {
  jobs := AsyncShellJobs()
  for pid, job in jobs {
    alive := false
    try alive := (ProcessGetName(pid) == job.exeName)
    if (alive)
      try ProcessClose(pid)
    try FileDelete(job.file)
  }
  jobs.Clear()
  SetTimer(AsyncShellWatchdog, 0)
  try DirDelete(A_Temp "\MyKeymap_AsyncShell")
}

/**
 * 通过 Shell 启动程序/打开链接/文档, 但不阻塞热键线程。
 * 
 * 原实现是同步 Shell.Application.ShellExecute: 它能避免以管理员身份启动普通
 * 程序, 但 explorer 无响应时会把热键线程一起卡死(无超时)。现在:
 *   1) 非管理员进程里的普通程序/目录/快捷方式(默认 open, show 为 0 或 1)
 *      直接用 Run 异步启动, 不走 Shell COM, 保留参数/工作目录;
 *   2) 其余情况(管理员进程/URL/shell:/ms-setting:/文档/快捷方式带参数/自定义
 *      verb 或 show)交给 helper 进程异步执行 Shell.Application.ShellExecute,
 *      保留原有的桌面用户启动语义, 主线程立即返回, 8s watchdog 兜底。
 * @param target 程序路径
 * @param arguments 参数
 * @param directory 工作目录
 * @param operation 选项 (runas/open/edit/print
 * @param show 是否显示
 */
ShellRun(target, arguments?, directory?, operation?, show?) {
  args := IsSet(arguments) ? arguments : ""
  dir := IsSet(directory) ? directory : ""
  op := IsSet(operation) ? operation : ""
  showGiven := IsSet(show) && show != ""
  showVal := 1
  if showGiven {
    try showVal := Integer(show)
  }

  ; 以管理员身份运行时直接 Run 会把普通程序也提权启动, 与原来经桌面 Shell
  ; 启动(保持普通权限)的语义不同, 因此这种情况不走直接 Run。
  if (!A_IsAdmin && (op == "" || StrLower(op) == "open")
    && (!showGiven || showVal == 0 || showVal == 1)) {
    attr := FileExist(target)
    if (attr != "") {
      SplitPath(target, , , &ext)
      ext := StrLower(ext)
      runOptions := (showVal == 0) ? "Hide" : ""
      direct := false
      if InStr(attr, "D") {
        direct := true                       ; 目录: Run 直接打开
      } else if (ext == "exe" || ext == "com") {
        direct := true                       ; 普通程序: 直接 CreateProcess
      } else if (ext == "lnk" && args == "") {
        direct := true                       ; 无参数的快捷方式: Run 直接启动
      }
      if direct {
        try {
          if (ext == "exe" || ext == "com")
            Run('"' target '"' (args != "" ? " " args : ""), dir, runOptions)
          else
            Run(target, dir, runOptions)
          return
        }
        ; Run 失败则落到 helper 兜底(由 Shell 给出最终结果)
      }
    }
  }

  ; 其余全部交给独立 helper 进程异步执行 Shell.Application.ShellExecute
  AsyncShellSubmit("shell", Map(
    "target", target,
    "arguments", args,
    "directory", dir,
    "operation", op,
    "show", showGiven ? String(showVal) : ""))
}

ActivateDesktop() {
  tmp := A_DetectHiddenWindows
  DetectHiddenWindows true
  if WinExist("ahk_class ForegroundStaging") {
    WinActivate
  }
  DetectHiddenWindows tmp
}

/**
 * 以管理员权限打开软件
 * @param target 程序路径
 * @param args 参数
 * @param workingDir 工作目录
 */
RunAsAdmin(target, args, workingDir, options) {
  try {
    Run("*RunAs " target " " args, workingDir, options)
  } catch Error as e {
    Tip("使用管理启动失败 " target ", " e.Message)
  }
}

/**
 * 运行程序或打开目录，用于解决打开的程序无法获取焦点的问题
 * @param target 程序路径
 * @param {string} args 参数
 * @param {string} workingDir 工作目录
 * @param {number} admin 是否为管理员启动
 * @returns {void} 
 */
RunPrograms(target, args := "", workingDir := "", admin := false, runInBackground := false) {
  ; 记录当前窗口的hwnd，当软件启动失败时还原焦点
  currentHwnd := WinExist("A")

  if !runInBackground {
    ActivateDesktop()
  }

  try {
    ; 补全程序路径
    programPath := CompleteProgramPath(target)

    ; 如果是文件夹直接打开
    if (InStr(FileExist(programPath), "D")) {
      Run(programPath)
      return
    }

    ; 避免在快捷方式无效，导致的程序卡住
    ShortcutTargetExist(programPath)

    if (admin) {
      runAsAdmin(programPath, args, workingDir, runInBackground ? "Hide" : "")
    } else {
      ; 直接 run "https://example.com" 会让 chrome 以管理员启动
      ; ShellRun 也支持 ms-setting: 或 shell: 或 http: 之类的链接
      ShellRun(programPath, args, workingDir, , runInBackground ? 0 : unset)
    }

  } catch Error as e {
    Tip(e.Message)
    ; 还原窗口焦点
    try WinActivate(currentHwnd)
    return
  }
}

/**
 * 快捷方式指向目标是否存在，不存在抛出异常
 * @param LnkPath 快捷方式路径
 */
ShortcutTargetExist(LnkPath) {
  if SubStr(LnkPath, -4) == ".lnk" {
    FileGetShortcut(LnkPath, &OutTarget)

    ; 没有获取到目标路径可能是因为是uwp应用的快捷方式
    ; 也有可能是ms-setting: 或shell:之类的连接
    if !OutTarget || SubStr(outTarget, 2, 2) != ":\"
      return

    if !FileExist(OutTarget)
      throw Error("快捷方式指向的目标不存在`n快捷方式: " LnkPath "`n指向目标: " OutTarget)
  }
}

/**
 * 激活窗口
 * @param winTitle AHK中的WinTitle
 * @param {number} isHide 窗口是否为隐藏窗口
 * @returns {number} 
 */
ActivateWindow(winTitle := "", isHide := false) {
  ; 如果匹配不到窗口且认为窗口为隐藏窗口时查找隐藏窗口
  hwnds := FindWindows(winTitle, (hwnd) => WinGetTitle(hwnd) != "")
  if ((!hwnds.Length) && isHide) {
    hwnds := FindHiddenWindows(winTitle)
    if hwnds.Length {
      WinShow(hwnds.Get(1))
      WinActivate(hwnds.Get(1))
      return true
    }
  }

  ; 如果匹配到则跳转，匹配不到返回0
  if (!hwnds.Length) {
    return 0
  }

  ; 只有一个窗口为最小化则切换否则最小化
  if (hwnds.Length = 1) {
    hwnd := hwnds.Get(1)
    ; 指定不为活动窗口或窗口被缩小则显示出来
    if (WinExist("A") != hwnd || WinGetMinMax(hwnd) = -1) {
      WinActivate(hwnd)
    } else {
      WinMinimize(hwnd)
    }
  } else {
    ; 如果多个窗口则来回切换
    LoopRelatedWindows(winTitle, hwnds)
  }

  return 1
}

/**
 * 查找隐藏窗口返回窗口的Hwnd 
 * @param winTitle AHK中的WinTitle
 * @returns {array} 
 */
FindHiddenWindows(winTitle) {
  WS_MINIMIZEBOX := 0x00020000
  WS_MINIMIZE := 0x20000000

  ; 窗口过滤条件
  ; 标题不为空、包含最小化按钮
  Predicate(hwnd) {
    if (WinGetTitle(hwnd) = "")
      return false

    style := WinGetStyle(hwnd)
    return style & WS_MINIMIZEBOX
  }

  ; 开启可以查找到隐藏窗口
  DetectHiddenWindows true
  hwnds := FindWindows(winTitle, Predicate)
  DetectHiddenWindows false

  return hwnds
}

/**
 * 返回与指定条件匹配的所有窗口
 * @param winTitle AHK中的WinTitle
 * @param predicate 过滤窗口方法，传过Hwnd，返回bool
 * @returns {array} 
 */
FindWindows(winTitle, predicate?) {
  temps := WinGetList(winTitle)
  ; 不需要做任何匹配直接返回
  if not (IsSet(predicate)) {
    return temps
  }

  hwnds := []
  for i, hwnd in temps {
    ; 当有谓词条件且满足时添加这个hwnd
    if predicate(hwnd) {
      hwnds.Push(hwnd)
    }
  }
  return hwnds
}

/**
 *  将程序路径或参数中的{selected} 替换为选中的文字
 * @param target 程序路径的引用
 * @param args 参数的引用
 * @returns {void|number} 
 */
ReplaceSelectedText(&target, &args) {
  text := GetSelectedText()
  if not (text) {
    text := ""
  }

  ; 如果是划词搜索且选中了 http 链接那么跳转链接
  if InStr(args, "https://") == 1 || InStr(target, "https://") == 1 {
    if InStr(text, "https://") || InStr(text, "http://") {
      args := InStr(args, "{selected}") ? Trim(text) : args
      target := InStr(target, "{selected}") ? Trim(text) : target
      return 1
    }
  }

  if InStr(args, "://") || InStr(target, "://") {
    text := URIEncode(text)
  }
  args := strReplace(args, "{selected}", text)
  target := strReplace(target, "{selected}", text)

  return 1
}

/**
 * 获取选中的文字
 * @returns {void|string} 
 */
; 前台窗口是否已挂起(无响应)。IsHungAppWindow 只查询窗口状态, 不会阻塞。
IsForegroundHung() {
  hwnd := DllCall("GetForegroundWindow", "Ptr")
  if !hwnd
    return false
  return DllCall("IsHungAppWindow", "Ptr", hwnd, "Int") != 0
}

GetSelectedText() {
  ; Bug2: 前台进程(如 explorer)挂起时, ^c 永远不会写入剪贴板, ClipWait 只会白等。
  ; 先用无阻塞的 IsHungAppWindow 预检, 挂起时直接提示返回, 不动剪贴板。
  if IsForegroundHung() {
    Tip(Translation().no_items_selected, -700)
    return
  }

  ; 旧实现清空剪贴板后 ClipWait 失败直接 return, 会把用户原剪贴板弄丢;
  ; 现在先保存原剪贴板(A_Clipboard 受 #ClipboardTimeout 500 限制, 被占用超时
  ; 会抛错, 这里 catch 后直接放弃本次操作, 不动剪贴板), 任何路径都在 finally 恢复。
  temp := ""
  try {
    temp := A_Clipboard
  } catch {
    Tip(Translation().no_items_selected, -700)
    return
  }

  text := ""
  got := false
  try {
    A_Clipboard := ""
    Send("^c")
    ; 有界等待从 0.4s 缩短为 0.25s: 前台已通过 hung 预检, 正常 Ctrl+C 远快于此
    got := ClipWait(0.25)
    if got
      text := A_Clipboard
  } catch {
    got := false
  } finally {
    ; 成功/超时/异常都恢复原剪贴板
    try A_Clipboard := temp
  }

  if !got {
    Tip(Translation().no_items_selected, -700)
    return
  }
  return RTrim(text, "`r`n")
}

/**
 * url 编码
 * 来源: https://www.autohotkey.com/boards/viewtopic.php?t=112741
 * @param Uri 需要编码的文本
 * @param {string} encoding 编码格式
 * @returns {string} 
 */
URIEncode(Uri, encoding := "UTF-8") {
  res := ""
  var := Buffer(StrPut(Uri, encoding), 0)
  StrPut(Uri, var, encoding)
  pos := 1
  ; 按字节遍历 buffer 中的 utf-8 字符串, 注意字符串有  null-terminator
  While pos < var.Size {
    code := NumGet(var, pos - 1, "UChar")
    if (code >= 0x30 && code <= 0x39) || (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A)
      res .= Chr(code)
    else
      res .= "%" . Format("{:02X}", code)
    pos++
  }
  return res
}

/**
 * 启动InputHook，并返回EndReason
 * @param ih InputHook对象
 * @returns {void} 
 */
StartInputHook(ih) {
  ; 禁用所有热键
  Suspend(true)

  ; RAlt 映射到 LCtrl 后,  按下 RAlt 再触发 Capslock 命令会导致 LCtrl 键一直处于按下状态
  if GetKeyState("LCtrl") {
    Send("{LCtrl Up}")
  }

  ; 启动监听等待输入匹配后关闭监听
  ih.Start()
  endReason := ih.Wait()
  ih.Stop()
  ; 恢复所有热键
  Suspend(false)

  return endReason
}

/**
 * 发送消息到命令提示框
 * @param msg 消息编号
 * @param {number} wParam 消息参数
 */
PostMessageToCpasAbbr(msg, wParam := 0) {
  temp := A_DetectHiddenWindows
  DetectHiddenWindows(1)
  ; 调用 WinExist 的耗时都不超过 2ms, 没必要做缓存了
  if WinExist("ahk_class MyKeymap_Command_Input ahk_exe MyKeymap-CommandInput.exe") {
    PostMessage(msg, wParam, 0)
  } else {
    Tip("无法找到命令框, 可能需要重启 MyKeymap", -3000)
  }
  DetectHiddenWindows(temp)
}

/**
 * 关闭顶部命令提示框
 */
HideCaspAbbr() {
  PostMessageToCpasAbbr(0x0400 + 0x0002)
}

/**
 *  将键入的值发送到输入框
 * @param ih InputHook 对象
 * @param char 发送的字符
 */
PostCharToCaspAbbr(ih?, char?) {
  PostMessageToCpasAbbr(0x0102, Ord(SubStr(char, -1)))
}

PostBackspaceToCaspAbbr(ih, vk, sc) {
  PostMessageToCpasAbbr(0x0102, 0x8)
}

/**
 * 判断当前窗口是不是桌面
 */
IsDesktop() {
  return WinActive("Program Manager ahk_class Progman") || WinActive("ahk_class WorkerW")
}

/**
 * 获取当前焦点在哪个显示器上
 * @param x 窗口X轴的长度
 * @param y 窗口y轴的长度
 * @param {number} default 显示器下标
 * @returns {string|number} 匹配的显示器下标
 */
GetMonitorAt(x, y, default := 1) {
  m := SysGet(80)
  loop m {
    MonitorGet(A_Index, &l, &t, &r, &b)
    if (x >= l && x <= r && y >= t && y <= b)
      return A_Index
  }
  return default
}

/**
 * 当前窗口是最大化还是最小化
 * @param {string} winTitle AHK中的WinTitle
 * @returns {number} 
 */
WindowMaxOrMin(winTitle := "A") {
  return WinGetMinMax(winTitle)
}

/**
 * 将文本转换为Html
 * @param text 需要转换的文本
 * @param color HEX颜色值
 * @param fontFamily 字体
 * @returns {string} 
 */
FormatHtmlStyle(text, color, fontFamily) {
  style := "Color: '" color "'; font-fontFamily: '" fontFamily ";"

  text := HtmlEncode(text)
  html := "<HTML> <head><meta http-equiv='Content-type' content='text/html;charset=UTF-8'></head> <body> <!--StartFragment-->"
  if (InStr(text, "`n")) {
    html .= "<span style='" style "'><pre>" text "</pre></span>"
  } else {
    html .= "<span style='" style "'>" text "</span>"
  }
  html .= "<!--EndFragment--></body></HTML>"
  return html
}

/**
 * Html编码
 * @param text 需要编码的文本
 * @returns {void} 
 */
HtmlEncode(text) {
  text := strReplace(text, "&", "&amp;")
  text := strReplace(text, "<", "&lt;")
  text := strReplace(text, ">", "&gt;")
  text := strReplace(text, "" "", "&quot;")
  text := strReplace(text, " ", "&nbsp;")
  return text
}

/**
 * Map根据值找到键
 * @param m Map
 * @param value 值
 */
MapFindKey(m, targetValue) {
  for key, value in m {
    if (value == targetValue)
      return key
  }
}

/**
 * 获取活动窗口的位置和宽高
 * @param hwnd 窗口句柄
 */
GetWindowPositionOffset(hwnd) {
  rect := Buffer(16, 0)
  er := DllCall("dwmapi\DwmGetWindowAttribute"
    , "UPtr", hwnd  ; HWND  hwnd
    , "UInt", 9     ; DWORD dwAttribute (DWMWA_EXTENDED_FRAME_BOUNDS)
    , "UPtr", rect.Ptr ; PVOID pvAttribute
    , "UInt", rect.size  ; DWORD cbAttribute
    , "UInt")       ; HRESULT
  If er
    DllCall("GetWindowRect", "UPtr", hwnd, "UPtr", rect.Ptr, "UInt")

  r := Object()
  ; 窗口左到屏幕左边
  r.x1 := NumGet(rect, 0, "Int")
  ; 窗口上到屏幕上边
  r.y1 := NumGet(rect, 4, "Int")
  ; 窗口左到屏幕右边
  r.x2 := NumGet(rect, 8, "Int")
  ; 窗口上到屏幕下边
  r.y2 := NumGet(rect, 12, "Int")
  ; 窗口宽度
  r.w := Abs(max(r.x1, r.x2) - min(r.x1, r.x2))
  ; 窗口长度
  r.h := Abs(max(r.y1, r.y2) - min(r.y1, r.y2))

  return r
}

/**
 * 将文本粘贴到当前程序中
 * @param text 文本
 */
PasteToPrograms(text) {
  ; 剪贴板被其它进程占用超过 #ClipboardTimeout 时会抛错, 捕获后不抛到热键线程
  try {
    A_Clipboard := text
  } catch {
    Tip(Translation().copy_failed)
    return
  }
  Send("{LShift down}{Insert down}{Insert up}{LShift up}")
}

/**
 * 没有活动窗口或是桌面返回True 反之返回false
 */
NotActiveWin() {
  return IsDesktop() || not WinExist("A")
}

; 依次激活窗口(params*) {
;   for index, param in params {
;     if !WinActive(param) && WinExist(param) {
;       WinActivate
;       return
;     }
;   }
; }

ShowFileInFoler(filepath) {
  ; Bug2: 不在热键线程里同步调用 SHParseDisplayName / SHOpenFolderAndSelectItems。
  ; explorer 或注册表重定向的自定义资源管理器无响应时, 这两个同步 Shell API
  ; 会把 AHK 单线程热键线程无限期挂住且无法中断。改为写请求文件 + 非阻塞
  ; 启动 helper 进程 bin\AsyncShell.ahk (helper 内去做 CoInitializeEx/try/finally
  ; 释放 pidl/检查 HRESULT), 主线程立即返回; watchdog(8s) 超时结束 helper。
  if (filepath == "")
    return
  try {
    AsyncShellSubmit("showfile", Map("path", filepath))
  } catch Error as e {
    Tip("打开文件所在位置失败: " e.Message)
  }
}

Join(sep, params*) {
  str := ""

  for index, param in params
    str .= sep . param

  return SubStr(str, StrLen(sep) + 1)
}