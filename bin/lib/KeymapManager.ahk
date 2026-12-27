class KeymapManager {
  static GlobalKeymap := Keymap("GlobalKeymap")
  static Stack := Array(this.GlobalKeymap)
  static L := { toLock: false, locked: false, show: false, toggle: false }

  static NewKeymap(globalHotkey, name, delay, disableAt) {
    if globalHotkey == "customHotkeys" {
      return this.GlobalKeymap
    }

    ; 在全局 keymap 中添加一个 globalHotkey, 用来激活指定的 keymap, 例如 CapsLock 模式
    ; 让这些 globalHotkey 在特定程序中被禁用, 也就实现了 MyKeymap 在特定程序中被禁用
    winTitle := this.GlobalKeymap.DisabledAt
    if disableAt {
      winTitle := disableAt
    }
    conditionType := winTitle ? 3 : 0
    return this.AddSubKeymap(this.GlobalKeymap, globalHotkey, name, delay, winTitle, conditionType)
  }

  static AddSubKeymap(parent, hk, name := "", delay := 0, winTitle := "", conditionType := 0) {
    waitKey := ExtractWaitKey(hk)
    subKeymap := Keymap(name, waitKey, hk, delay)
    handler(thisHotkey) {
      this.Activate(subKeymap)
      this._postHandler()
    }
    parent.Map(hk, handler, , winTitle, conditionType)
    return subKeymap
  }

  static _handleDelay(keymap) {
    if keymap.delay {
      ; Tip(keymap.Name " " keymap.delay)
      ih := InputHook("T" keymap.delay)
      ih.KeyOpt("{All}", "E")
      ih.Start()
      ; Suspend
      while true {
        if !ih.InProgress && ih.EndReason == "Timeout" {
          ; Suspend
          break
        }
        if !GetKeyState(keymap.WaitKey, "P") || (!ih.InProgress && ih.EndReason != "Timeout") {
          ih.Stop()
          Send("{blind}{" keymap.WaitKey "}{" ih.EndKey "}")
          KeyWait(keymap.WaitKey)
          ; Suspend
          return true
        }
      }
    }
  }

  static Activate(keymap) {
    if this._handleDelay(keymap) {
      return
    }
    parent := this.Stack[-1]
    locked := this.Stack[1]
    ; 比如锁住 3 模式再按 3 键触发 3 模式应该没效果
    if keymap != locked {
      this.Stack.Push(keymap)
      keymap.Enable(parent)
    }
    startTick := A_TickCount
    keymap.Wait(startTick)
    if keymap != locked {
      this.Stack.Pop()
      keymap.Disable()
    }
  }

  static _postHandler() {
    ; 等松开全部按钮时才处理锁定逻辑
    if this.Stack.Length != 1 || !this.L.toLock {
      return
    }

    ; 未锁定
    if !this.L.locked {
      this.ShowToolTip("Lock " this.L.toLock.Name, this.L.show)
      this._lock()
      ; 锁定时注册个函数, 用于自动关闭锁定, TaskSwitch 模式会用到这个
      if this.L.locked.AfterLocked {
        SetTimer(this.L.locked.AfterLocked, -1)
      }
      return
    }

    ; 已经锁定了自己
    if this.L.toLock == this.L.locked {
      this.L.toLock := false ; 别忘了清除状态
      if !this.L.toggle {
        return
      }
      this.ShowToolTip("Lock: Off", this.L.show)
      this.Unlock()
      return
    }

    ; 锁定了别的模式, 那么切换成锁定自己
    if this.L.toLock != this.L.locked {
      this.ShowToolTip("从 " this.L.locked.Name "`n切换到 " this.L.toLock.Name, this.L.show)
      this.Unlock()
      this._lock()
      ; 锁定时注册个函数, 用于自动关闭锁定, TaskSwitch 模式会用到这个
      if this.L.locked.AfterLocked {
        SetTimer(this.L.locked.AfterLocked, -1)
      }
      return
    }

  }

  static SetLockRequest(toLock, toggle, show) {
    this.L.toLock := toLock
    this.L.toggle := toggle
    this.L.show := show
  }

  static ClearLockRequest() {
    KeymapManager.L.toLock := false
  }

  static _lock() {
    if this.L.toLock {
      this.L.toLock.Enable(this.GlobalKeymap)
      this.Stack[1] := this.L.toLock
      this.L.locked := this.L.toLock
      this.L.toLock := false
    }
  }

  static Unlock() {
    ; 这里不好用 this, 因为 Unlock 函数会被取出来, 然后 this 指向会变
    if KeymapManager.L.locked {
      KeymapManager.L.locked.Disable()
      KeymapManager.Stack[1] := KeymapManager.GlobalKeymap
      KeymapManager.L.locked := false
    }
  }


  static ShowToolTip(msg, show := true) {
    if !show {
      return
    }
    Tip(msg)
  }

  class ActionList {
    actions := []
    static conditionMap := Map(
      0, _ => true,
      1, winTitle => WinActive(winTitle),
      2, winTitle => WinExist(winTitle),
      3, winTitle => !WinActive(winTitle),
      4, winTitle => !WinExist(winTitle),
    )

    Run() {
      m := KeymapManager.ActionList.conditionMap
      for a in this.actions {
        if !m.Has(a.conditionType) {
          continue
        }
        if a.conditionType == 0 && !IsSet(fn) {
          fn := a.fn
          continue
        }
        if m.Get(a.conditionType)(a.winTitle) {
          fn := a.fn
          break
        }
      }
      if IsSet(fn) {
        fn()
      }
    }

    Add(conditionType, winTitle, fn) {
      this.actions.Push({
        conditionType: conditionType,
        winTitle: winTitle,
        fn: fn,
      })
    }
  }
}


class Keymap {
  __New(name := "", waitKey := "", hotkey := "", delay := 0) {
    this.Name := name
    this.WaitKey := waitKey
    this.Hotkey := hotkey
    this.SinglePressAction := KeymapManager.ActionList()
    this.M := Map()
    this.M.CaseSense := "Off"
    this.ToggleLock := this._lockOrUnlock.Bind(this)
    this.AfterLocked := false
    this.parent := false
    this.toRestore := Array()
    this.delay := delay
  }

  class _Hotkey {
    __New(name, handler, options, winTitle, conditionType) {
      this.name := ExtractWaitKey(name) ; 把带修饰符的热键视为同名热键
      this.rawName := name
      this.handler := handler
      this.options := options
      this.winTitle := winTitle
      this.conditionType := conditionType
      this.enabled := false
    }
    Enable() {
      if this.enabled {
        ; B-5: 生产路径禁止模态 MsgBox. 弹窗会挂住当前热键线程(single thread),
        ; 触发键的 up 因此得不到处理, 表现为"前置触发键长时间滞留". 改为非阻塞日志.
        OutputDebug("[MyKeymap] unexpected state: _Hotkey.Enable 时 enabled 已为 true, hk=" this.rawName)
      }
      ; R3: 「设上下文 -> 注册 -> 复位上下文」必须是原子的。
      ; 复位走 finally: 只要 Hotkey() 抛错就一定会执行, 否则 #HotIf 会留在当前线程,
      ; 后续注册的热键被挂到错误条件上 => "某些键在某些窗口莫名失效"(用户描述成漏键)。
      ;
      ; 关于 enabled: AHK 的 Hotkey() 对非法键名抛的 ValueError 是"延迟抛"
      ; (实测: 抛错语句**之后**的语句仍然执行, 之后才把异常抛出)。
      ; 所以 `this.enabled := true` 会先跑掉, 单靠语句顺序分不清成败, 必须显式 catch
      ; 把状态回滚 —— 否则会留下"状态说自己在生效、实际没有任何热键"的鬼键,
      ; 之后 Disable 判定错乱。这里也不再把异常冒泡出去: 上层 Keymap.Enable() 负责
      ; 逐键隔离, 单个坏键不该让整个脚本起不来。
      this.hotifContext(this.winTitle, this.conditionType, true)
      try {
        Hotkey(this.rawName, this.handler, "On" this.options)
        this.enabled := true
        ; 若该 up 热键曾在拖拽会话期间被延迟关闭(挂起列表), 现在重新启用成功, 取消挂起:
        ; 否则会话结束时会把正在使用的热键又关掉。
        DragCancelPendingUpHotkeyOff(this)
      } catch as e {
        this.enabled := false
        OutputDebug("[MyKeymap] _Hotkey.Enable 注册失败, 跳过: hk=" this.rawName
          . " err=" Type(e) ": " e.Message)
      } finally {
        this.hotifContext(this.winTitle, this.conditionType, false)
      }
    }

    Disable() {
      ; 拖拽 up 保护(D2-P0/D2a/D2d): 拖拽会话进行中绝不能关掉能结束该会话的 up 热键。
      ; 典型路径: 子 keymap 结束时 Keymap.Disable() 逐个 Hotkey(...,"Off") 掉同一 keymap 的
      ; `XButton1 up`; 或 Keymap.Enable() 为祖先同名热键做 Disable/Restore 时顺手关掉它。
      ; 一旦关掉, 物理 up 事件无人接收, 会话只能等 30s 硬超时(其它窗口全点不了)。
      ; 这里不关它、也不改 enabled(与实际 Hotkey On 状态保持一致, 防状态错乱),
      ; 而是挂到 DragPendingUpHotkeys, 由 StopDragWindowForKey 在会话结束后补关。
      if this.enabled && DragSessionOwnsUpHotkey(this.name) {
        OutputDebug("[MyKeymap] 拖拽会话进行中, 延迟关闭 up 热键: hk=" this.rawName)
        DragDeferUpHotkeyOff(this)
        return
      }
      if !this.enabled {
        ; B-5: 同上. 该分支在 Keymap.Disable() 遍历全部热键时很容易命中,
        ; 原来每次都会弹窗, 是"滞留"最频繁的来源.
        OutputDebug("[MyKeymap] unexpected state: _Hotkey.Disable 时 enabled 已为 false, hk=" this.rawName)
      }
      ; R3: 同上, 复位进 finally。并且允许"从未注册成功"的键走到这里:
      ; 那种键在 AHK 侧不存在, Hotkey(...,"Off") 会抛 TargetError(Nonexistent hotkey),
      ; 而 Keymap.Disable() 是在 Activate 的 finally 里被调用的 —— 这里抛错就会跳过
      ; 收尾(Pop/恢复上级热键), 栈从此残留。吞掉并记录即可: 目标状态(未注册)本就成立。
      this.hotifContext(this.winTitle, this.conditionType, true)
      try {
        Hotkey(this.rawName, "Off")
      } catch as e {
        OutputDebug("[MyKeymap] _Hotkey.Disable 跳过未注册键: hk=" this.rawName
          . " err=" Type(e) ": " e.Message)
      } finally {
        this.enabled := false
        this.hotifContext(this.winTitle, this.conditionType, false)
      }
    }

    hotifContext(winTitle, conditionType, begin) {
      if winTitle == "" || conditionType == 0 {
        HotIf()
      }
      switch conditionType {
        case 1: begin ? HotIfWinactive(winTitle) : HotIfWinactive()
        case 2: begin ? HotIfWinExist(winTitle) : HotIfWinExist()
        case 3: begin ? HotIfWinNotactive(winTitle) : HotIfWinNotactive()
        case 4: begin ? HotIfWinNotExist(winTitle) : HotIfWinNotExist()
        case 5: begin ? HotIf(winTitle) : HotIf()
      }
    }
  }

  Map(hotkeyName, handler, keymapToLock := false, winTitle := "", conditionType := 0, options := "") {
    wrapper := Keymap._wrapHandler(handler, keymapToLock)
    ; 用 = 表示忽略大小写进行字符串比较
    if hotkeyName = "singlePress" {
      this.SinglePressAction.Add(conditionType, winTitle, wrapper.Bind("singlePress"))
      return
    }
    ; If Action is a hotkey name, its original function is used;
    ; This is usually used to restore a hotkey's original function after having changed it
    if handler == "handled_in_hot_if" {
      wrapper := hotkeyName
    }

    hk := Keymap._Hotkey(hotkeyName, wrapper, options, winTitle, conditionType)
    if !this.M.Has(hk.name) {
      this.M[hk.name] := Array()
    }
    this.M[hk.name].Push(hk)
  }


  static _wrapHandler(handler, keymapToLock) {
    wrapper(thisHotkey) {
      handler(thisHotkey)
      ; 执行完热键动作后, 可能要锁定某个 keymap
      if !keymapToLock {
        return
      }
      KeymapManager.SetLockRequest(keymapToLock, false, false)

      ; 这种情况是, 锁住后直接执行热键, 没有按下任何引导键 ( 比如先锁住 Caps 然后直接按 E )
      if KeymapManager.Stack.Length == 1 {
        KeymapManager._postHandler()
      }
    }
    return wrapper
  }

  _lockOrUnlock(thiHotkey) {
    KeymapManager.SetLockRequest(this, true, true)
    ; 这种情况是, 锁住后直接执行热键, 没有按下任何引导键 ( 比如先锁住 Caps 然后直接按 E )
    if KeymapManager.Stack.Length == 1 {
      KeymapManager._postHandler()
    }
  }

  Wait(startTick) {
    ; 先处理一般情况, 不用鼠标按钮作为触发键
    if !InStr(this.Hotkey, "button") {
      KeyWait(this.WaitKey)
      if (A_PriorKey = this.WaitKey && (A_TickCount - startTick < 450)) {
        this.SinglePressAction.Run()
      }
      return
    }
    ; 使用鼠标按钮作为触发键, 尝试兼容其他鼠标手势软件
    mouseMoved := false
    thisHotkey := A_ThisHotkey
    CoordMode("Mouse", "Screen")

    MouseGetPos(&x1, &y1)
    while !KeyWait(this.WaitKey, "T0.01") {
      MouseGetPos(&x2, &y2)
      ; D2a: 拖拽会话活跃时不要因为移动 >10px 就 break —— 原来一移动就退出 keymap,
      ; 经 finally 调 keymap.Disable() 会关掉同 keymap 的拖拽 up 热键, 拖拽必然卡到 30s。
      ; 拖拽期间继续等 WaitKey 松开(或 20s 总超时)即可。
      if !DragSessionActive() && (Abs(x2 - x1) > 10 || Abs(y2 - y1) > 10) {
        mouseMoved := true
        break
      }
      if thisHotkey != A_ThisHotkey {
        KeyWait(this.WaitKey)
        break
      }
    }

    ; 拖拽会话活跃时跳过末尾 450ms 内的 singlePress / 补发 WaitKey Down/Up:
    ; 补发的 Down/Up 会与拖拽自己的 up 热键抢先并制造 down/up 不对称(捕获滞留风险)。
    if (thisHotkey = A_ThisHotkey && (A_TickCount - startTick < 450) && !DragSessionActive()) {
      if !mouseMoved {
        this.SinglePressAction.Run()
      } else {
        Send("{blind}{" this.WaitKey " Down}")
        KeyWait(this.WaitKey)
        Send("{blind}{" this.WaitKey " Up}")
      }
    }
  }
  ; 启用 keymap
  Enable(parent := false) {
    if this.parent && parent {
      MsgBox "bug"
    }
    this.parent := parent

    ; 方案 1
    ; if parent {
    ;   if parent == KeymapManager.Stack[1] {
    ;     ; 只禁用同名的
    ;     for name in this.M {
    ;       km := parent
    ;       while km {
    ;         ; 遍历祖先, 如果首个 km 存在同名热键, 那么禁用掉
    ;         if km.DisableHotkey(name) {
    ;           item := { keymap: km, hotkey: name }
    ;           this.toRestore.Push(item)
    ;           break
    ;         }
    ;         km := km.parent
    ;       }
    ;     }
    ;   } else {
    ;     ; 直接禁用 parent 中所有热键
    ;     for name in parent.M {
    ;       if name == this.hotkey {
    ;         continue
    ;       }
    ;       parent.DisableHotkey(name)
    ;       item := { keymap: parent, hotkey: name }
    ;       this.toRestore.Push(item)
    ;     }
    ;   }
    ; }

    for name in this.M {
      ; 方案 2 只禁用同名热键
      km := parent
      while km {
        ; 遍历祖先, 如果首个 km 存在同名热键, 那么禁用掉
        if km.DisableHotkey(name) {
          item := { keymap: km, hotkey: name }
          this.toRestore.Push(item)
          break
        }
        km := km.parent
      }
      this.EnableHotkey(name)
    }
  }


  Disable() {
    for name in this.M {
      this.DisableHotkey(name)
    }
    while this.toRestore.Length > 0 {
      item := this.toRestore.Pop()
      item.keymap.EnableHotkey(item.hotkey)
    }
    this.parent := false
  }

  ; 启用 keymap 中所有名为 name 的热键
  EnableHotkey(name) {
    if !this.M.Has(name) {
      return
    }
    for hk in this.M[name] {
      hk.Enable()
    }
  }

  DisableHotkey(name) {
    hks := this.M.Get(name, false)
    if !hks {
      return
    }
    for hk in hks {
      hk.Disable()
    }
    return hks.Length > 0
  }

  RemapKey(a, b, winTitle := "", conditionType := 0) {
    if b ~= "i)control|ctrl|shift|alt|win" {
      downHandler(thisHotkey) {
        HoldDownModifierKey(b)
      }
      this.Map("*" a, downHandler, , winTitle, conditionType)
      return
    }

    ; Remap 容易让按键卡在按下状态, 改成 Send 好一点
    hk := "*" a
    keys := b
    if keys ~= "^\w+$" {
      keys := "{blind}{" b "}"
    }
    this.SendKeys(hk, keys, winTitle, conditionType)

    ; downHandler(thisHotkey) {
    ;   SetKeyDelay -1
    ;   Send "{Blind}{" b " DownR}"
    ; }
    ; upHandler(thisHotkey) {
    ;   SetKeyDelay -1
    ;   Send "{Blind}{" b " Up}"
    ; }
    ; this.Map("*" a, downHandler, , winTitle, conditionType)
    ; this.Map("*" a " up", upHandler, , winTitle, conditionType)
  }

  SendKeys(hk, keys, winTitle := "", conditionType := 0) {
    handler(thisHotkey) {
      Send(keys)
    }
    this.Map(hk, handler, , winTitle, conditionType)
  }

  RemapInHotIf(a, b, winTitle := "", conditionType := 0) {
    h := "handled_in_hot_if"
    ; 跳过这两个特殊玩意, 因为无法引用他们的 handler
    if b = "AltTab" || b = "ShiftAltTab" {
      return
    }
    ; 如果 b 的名字不是键名, 那么不构成重映射
    if GetKeyName(ExtractWaitKey(b)) == "" {
      this.Map(a, h, , winTitle, conditionType)
    } else {
      this.Map("*" a, h, , winTitle, conditionType)
      this.Map("*" a " up", h, , winTitle, conditionType)
    }
  }
}

class MouseKeymap extends Keymap {

  __New(name, keepMouseMode, mouseTip, single, repeat, delay1, delay2, scrollOnceLineCount, scrollDelay1, scrollDelay2, slowKeymap := false) {
    super.__New(name)
    this.keepMouseMode := keepMouseMode
    this.single := single
    this.repeat := repeat
    this.delay1 := delay1
    this.delay2 := delay2
    this.scrollOnceLineCount := scrollOnceLineCount
    this.scrollDelay1 := scrollDelay1
    this.scrollDelay2 := scrollDelay2
    this.slowKeymap := slowKeymap
    this.mouseTip := mouseTip

    this.MoveMouseUp := this._moveMouse.Bind(this, 0, -1)
    this.MoveMouseDown := this._moveMouse.Bind(this, 0, 1)
    this.MoveMouseLeft := this._moveMouse.Bind(this, -1, 0)
    this.MoveMouseRight := this._moveMouse.Bind(this, 1, 0)
    this.ScrollWheelUp := this._scrollWheel.Bind(this, 1)
    this.ScrollWheelDown := this._scrollWheel.Bind(this, 2)
    this.ScrollWheelLeft := this._scrollWheel.Bind(this, 3)
    this.ScrollWheelRight := this._scrollWheel.Bind(this, 4)

    ; 鼠标模式中按任意键退出, 经常会忘记按 N/Space 键退出
    keys := "abcdefghijklmnopqrstuvwxyz"
    h := this.ExitAndSendThisKey()
    for _, k in StrSplit(keys) {
      this.Map("*" k, h)
    }
  }

  _moveMouse(directionX, directionY, thisHotkey) {
    key := ExtractWaitKey(thisHotkey)
    MouseMove(directionX * this.single, directionY * this.single, 0, "R")
    (this.mouseTip && this.mouseTip.Show())
    release := KeyWait(key, this.delay1)
    if release {
      return
    }
    while !release {
      MouseMove(directionX * this.repeat, directionY * this.repeat, 0, "R")
      (this.mouseTip && this.mouseTip.Show())
      release := KeyWait(key, this.delay2)
    }
  }

  _scrollWheel(direction, thisHotkey) {
    if this.slowKeymap {
      this.clearOrUnlock(false)
    }
    key := ExtractWaitKey(thisHotkey)
    switch (direction) {
      case 1: MouseClick("WheelUp", , , this.scrollOnceLineCount)
      case 2: MouseClick("WheelDown", , , this.scrollOnceLineCount)
      case 3: MouseClick("WheelLeft", , , this.scrollOnceLineCount)
      case 4: MouseClick("WheelRight", , , this.scrollOnceLineCount)
    }
    if InStr(key, "Wheel") {
      return ; 滚轮按钮没有 up 事件所以不能 KeyWait
    }
    release := KeyWait(key, this.scrollDelay1)
    if release {
      return
    }
    while !release {
      switch (direction) {
        case 1: MouseClick("WheelUp", , , this.scrollOnceLineCount)
        case 2: MouseClick("WheelDown", , , this.scrollOnceLineCount)
        case 3: MouseClick("WheelLeft", , , this.scrollOnceLineCount)
        case 4: MouseClick("WheelRight", , , this.scrollOnceLineCount)
      }
      release := KeyWait(key, this.scrollDelay2)
    }
  }

  clearOrUnlock(keepMouseMode) {
    ; 没有 slowKeymap 说明 this 是 slow 模式, 要解锁
    if !this.slowKeymap {
      ; 用户想点击后不退出鼠标模式
      if keepMouseMode {
        return
      }
      ; 进行解锁的前提是没有按下其他模式, 否则会两次禁用同一热键
      if KeymapManager.Stack.Length > 1 {
        return
      }
      KeymapManager.Unlock()
      (this.mouseTip && this.mouseTip.Hide())
      return
    }
    ; slowKeymap 不为空说明 this 是 fast 模式, 如果发现已经锁定了 slow 模式, 要解锁
    if KeymapManager.L.locked == this.slowKeymap {
      if keepMouseMode {
        return
      }
      KeymapManager.SetLockRequest(this.slowKeymap, true, false) ; 通过 toggle 锁定状态实现解锁
      (this.mouseTip && this.mouseTip.Hide())
    } else {
      ; 清空锁定请求
      KeymapManager.ClearLockRequest()
      (this.mouseTip && this.mouseTip.Hide())
    }
  }

  LButton() {
    handler(thisHotkey) {
      Send("{blind}{LButton}")
      this.clearOrUnlock(this.keepMouseMode)
    }
    return handler
  }

  RButton() {
    handler(thisHotkey) {
      SendMouseButton("RButton")
      this.clearOrUnlock(this.keepMouseMode)
    }
    return handler
  }

  MButton() {
    handler(thisHotkey) {
      SendMouseButton("MButton")
      this.clearOrUnlock(this.keepMouseMode)
    }
    return handler
  }

  LButtonDown() {
    handler(thisHotkey) {
      Send("{blind}{LButton DownR}")
    }
    return handler
  }

  LButtonUp() {
    handler(thisHotkey) {
      Send("{blind}{LButton Up}")
      this.clearOrUnlock(false)
    }
    return handler
  }

  ExitMouseKeyMap() {
    handler(thisHotkey) {
      this.clearOrUnlock(false)
    }
    return handler
  }

  ExitAndSendThisKey() {
    handler(thisHotkey) {
      this.clearOrUnlock(false)
      Send("{blind}{" ExtractWaitKey(thisHotkey) "}")
    }
    return handler
  }
}


class TaskSwitchKeymap extends Keymap {

  __New(up, down, left, right, delete, enter) {
    super.__New("Task Switch")
    this.SendKeys("x", "{delete}") ; 为了不影响之前习惯了 x 键关闭的用户
    this.SendKeys(up, "{up}")
    this.SendKeys(down, "{down}")
    this.SendKeys(left, "{left}")
    this.SendKeys(right, "{right}")
    this.SendKeys(delete, "{delete}")
    this.SendKeys(enter, "{enter}")
    this.AfterLocked := this.DeactivateTaskSwitch.Bind(this)
    GroupAdd("TASK_SWITCH_GROUP", "ahk_class MultitaskingViewFrame")
    GroupAdd("TASK_SWITCH_GROUP", "ahk_class XamlExplorerHostIslandWindow")
  }

  DeactivateTaskSwitch() {
    ; 先等 AltTab 窗口出现, 再等它消失, 然后解锁
    notTimedOut := WinWaitActive("ahk_group TASK_SWITCH_GROUP", , 0.5)
    if (notTimedOut) {
      WinWaitNotActive("ahk_group TASK_SWITCH_GROUP")
    }
    ; 在 AltTab 窗口出现时, 把锁定的模式切换到 3 模式, 这种情况无需解锁
    if KeymapManager.L.locked == this {
      KeymapManager.Unlock()
    }
  }
}

NoOperation(thisHotkey) {
}

ExtractWaitKey(hotkey) {
  waitKey := Trim(hotkey, " #!^+<>*~$")
  if InStr(waitKey, "&") {
    sp := StrSplit(waitKey, "&")
    waitKey := Trim(sp[2])
  }
  return waitKey
}

matchWinTitleCondition(winTitle, conditionType) {
  switch conditionType {
    case 1:
      return WinActive(winTitle)
    case 2:
      return WinExist(winTitle)
    case 3:
      return !WinActive(winTitle)
    case 4:
      return !WinExist(winTitle)
    case 5:
      return winTitle
  }
  return false
}

SendMouseButton(btn) {
  ; MyKeymap 输入的 RButton 被鼠标手势拦截, 鼠标手势认为用户想单击右键, 所以也发送 RButton
  ; 然而这个 RButton 又会触发 MyKeymap 的右键功能, 造成死循环, 所以在发送 RButton 前把右键暂停一下
  ; try Hotkey("*" btn, "Off")
  ; try Hotkey(btn, "Off")
  Suspend
  Send("{blind}{" btn "}")
  Sleep 50
  Suspend
  ; try Hotkey("*" btn, "On")
  ; try Hotkey(btn, "On")
}
