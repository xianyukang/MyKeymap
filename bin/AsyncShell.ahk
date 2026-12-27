#Requires AutoHotkey v2.0
; ============================================================================
; AsyncShell.ahk —— MyKeymap 的异步 Shell 操作 helper (Bug2)
;
; 为什么需要独立进程:
;   SHOpenFolderAndSelectItems / Shell.Application.ShellExecute 这类同步 Shell
;   调用在 explorer(或注册表重定向的自定义资源管理器) 无响应时会长时间阻塞, 且
;   AHK 单线程无法中断阻塞中的 DllCall/COM 调用, 会把整个热键线程一起挂住。
;   主热键线程(Functions.ahk)只负责写请求文件 + 非阻塞 Run 本脚本, 并设 8s
;   watchdog; 真正的 Shell 调用在本进程执行, 进程可被主线程结束。
;
; 用法: AutoHotkey64.exe /script bin\AsyncShell.ahk "<请求文件>"
;   请求文件为 UTF-8(无 BOM) 文本, 每行 key=<字段 value 的 UTF-8 字节十六进制>,
;   避免命令行引号 / 编码 / 换行 / 特殊字符转义问题。mode 字段:
;     showfile : path                          -> SHParseDisplayName + SHOpenFolderAndSelectItems
;     shell    : target/arguments/directory/operation/show
;                                              -> Shell.Application.ShellExecute
;   读到请求文件后立即删除(主进程 watchdog 也会兜底删除), 避免临时文件堆积。
; ============================================================================
#SingleInstance Off
#NoTrayIcon

ReqFile := A_Args.Length >= 1 ? A_Args[1] : ""
if (ReqFile == "")
  ExitApp(2)

text := ""
try {
  f := FileOpen(ReqFile, "r", "UTF-8-RAW")
  text := f.Read()
  f.Close()
} catch {
  ExitApp(2)
}
try FileDelete(ReqFile)

fields := Map()
for line in StrSplit(text, "`n", "`r") {
  if (line == "")
    continue
  pos := InStr(line, "=")
  if (pos < 2)
    continue
  fields[SubStr(line, 1, pos - 1)] := HexDecode(SubStr(line, pos + 1))
}

mode := fields.Has("mode") ? fields["mode"] : ""
if (mode == "showfile")
  ExitApp(DoShowFile(fields.Has("path") ? fields["path"] : ""))
if (mode == "shell")
  ExitApp(DoShellExecute(
    fields.Has("target") ? fields["target"] : "",
    fields.Has("arguments") ? fields["arguments"] : "",
    fields.Has("directory") ? fields["directory"] : "",
    fields.Has("operation") ? fields["operation"] : "",
    fields.Has("show") ? fields["show"] : ""))
ExitApp(2)

; 十六进制 -> UTF-8 字符串 (与 Functions.ahk 的 HexEncode 配对)
HexDecode(hex) {
  n := StrLen(hex) // 2
  buf := Buffer(n + 1, 0)
  i := 1, pos := 0
  while (i <= n * 2) {
    b := -1
    try b := Integer("0x" SubStr(hex, i, 2))
    if (b < 0 || b > 255)
      return ""
    NumPut("UChar", b, buf, pos)
    pos += 1
    i += 2
  }
  NumPut("UChar", 0, buf, pos)
  return StrGet(buf, n, "UTF-8")
}

; 打开文件夹并选中文件: 同步 Shell API 只在本 helper 进程里调用
DoShowFile(filepath) {
  if (filepath == "")
    return 2
  ; STA; RPC_E_CHANGED_MODE(0x80010106) 说明线程已用其它模式初始化过, 不算失败
  hrInit := DllCall("ole32\CoInitializeEx", "Ptr", 0, "UInt", 0x2, "UInt")
  if (hrInit >= 0x80000000 && hrInit != 0x80010106)
    return 3
  initialized := hrInit < 0x80000000
  pidl := 0
  hrOpen := 0
  try {
    ; 失败(负 HRESULT)时 pidl 保持 0, 不可释放
    hrParse := DllCall("shell32\SHParseDisplayName", "WStr", filepath, "Ptr", 0, "Ptr*", &pidl, "UInt", 0, "Ptr", 0, "UInt")
    if (hrParse >= 0x80000000 || pidl == 0)
      return 4
    ; S_OK=0, S_FALSE=1; 负 HRESULT(>=0x80000000)为失败
    hrOpen := DllCall("shell32\SHOpenFolderAndSelectItems", "Ptr", pidl, "UInt", 0, "Ptr", 0, "UInt", 0, "UInt")
  } finally {
    if (pidl != 0)
      DllCall("ole32\CoTaskMemFree", "Ptr", pidl)
    if (initialized)
      DllCall("ole32\CoUninitialize")
  }
  return hrOpen >= 0x80000000 ? 5 : 0
}

; 执行 ShellExecute (URL / shell: / ms-setting: / 文档 / 自定义 verb、show)
; 保留原 ShellRun 用 Shell.Application 启动的语义: 由桌面 Shell 以普通权限拉起,
; 而不是从提权的 MyKeymap 进程直接 CreateProcess(那样会把普通程序也提权)。
DoShellExecute(target, arguments, directory, operation, show) {
  if (target == "")
    return 2
  hrInit := DllCall("ole32\CoInitializeEx", "Ptr", 0, "UInt", 0x2, "UInt")
  if (hrInit >= 0x80000000 && hrInit != 0x80010106)
    return 3
  initialized := hrInit < 0x80000000
  showVal := 1  ; 缺省 SW_SHOWNORMAL, 与原 ShellExecute 省略参数时一致
  if (show != "") {
    try showVal := Integer(show)
  }
  rc := 0
  try {
    static VT_UI4 := 0x13, SWC_DESKTOP := ComValue(VT_UI4, 0x8)
    ComObject("Shell.Application").Windows.Item(SWC_DESKTOP).Document.Application
      .ShellExecute(target, arguments, directory, operation, showVal)
  } catch Error as e {
    rc := 6
  } finally {
    if (initialized)
      DllCall("ole32\CoUninitialize")
  }
  return rc
}
