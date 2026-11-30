//
//  TcodeInputController.swift
//  MacTcode
//
//  Created by maeda on 2024/05/26.
//

import Cocoa
import InputMethodKit

@objc(TcodeInputController)
class TcodeInputController: IMKInputController, Controller {
    let menuObj: NSMenu
    let inputLoggingMenuItem: NSMenuItem

    var modeStack: [Mode] = []
    /// 候補ウィンドウはプロセス全体で1つを共有する (issue #75)。
    /// IMKServerが内部で候補ウィンドウを所有しない参照で持っているらしく、
    /// コントローラごとに生成するとコントローラ解放後にIMKServer内で
    /// 解放済みオブジェクトにアクセスしてSIGSEGVになる疑いがある。
    /// そのため一度生成したら解放せず、static で保持し続ける。
    private static var sharedCandidateWindow: IMKCandidates?
    private static func obtainSharedCandidateWindow(server: IMKServer!) -> IMKCandidates {
        if let window = sharedCandidateWindow {
            return window
        }
        let window = IMKCandidates(server: server, panelType: kIMKSingleRowSteppingCandidatePanel)!
        sharedCandidateWindow = window
        return window
    }
    let candidateWindow: IMKCandidates
    var pendingKakutei: PendingKakuteiMode?
    var backspaceIgnore = 0
    var inputMode: InputMode = .tcode
   
    func setBackspaceIgnore(_ count: Int) {
        self.backspaceIgnore += count
        Log.i("Expecting \(backspaceIgnore) backspaces to be ignored")
    }

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        self.menuObj = NSMenu(title: "MacTcode")
        self.menuObj.addItem(withTitle: "学習/統計ファイルを更新", action: #selector(writeStatsToFile), keyEquivalent: "")
        self.menuObj.addItem(withTitle: "設定ファイルフォルダを開く", action: #selector(openConfigFolder), keyEquivalent: "")
        self.menuObj.addItem(withTitle: "サンプル設定ファイルを作成", action: #selector(createSampleConfigFile), keyEquivalent: "")
        self.inputLoggingMenuItem = self.menuObj.addItem(withTitle: "打鍵ログを開始", action: #selector(toggleInputLogging), keyEquivalent: "")

        candidateWindow = TcodeInputController.obtainSharedCandidateWindow(server: server)
        super.init(server: server, delegate: delegate, client: inputClient)
        setupCandidateWindow()
        Log.i("★★TcodeInputController: init self=\(ObjectIdentifier(self))")
    }

    override func menu() -> NSMenu! {
        updateInputLoggingMenuItem()
        return menuObj
    }

    private func updateInputLoggingMenuItem() {
        if InputLogRecorder.i.isRecording {
            inputLoggingMenuItem.title = "打鍵ログを停止"
            inputLoggingMenuItem.state = .on
        } else {
            inputLoggingMenuItem.title = "打鍵ログを開始"
            inputLoggingMenuItem.state = .off
        }
    }

    @objc
    func openConfigFolder() {
        let url = UserConfigs.i.macTcodeURL
        NSWorkspace.shared.open(url)
    }

    @objc
    func writeStatsToFile() {
        InputStats.i.writeStatsToFile(force: true)
    }

    @objc
    func createSampleConfigFile() {
        UserConfigs.i.createSampleConfigFile()
    }

    @objc
    func toggleInputLogging() {
        if InputLogRecorder.i.isRecording {
            InputLogRecorder.i.stop(reason: "menu")
            updateInputLoggingMenuItem()
            return
        }
        do {
            let url = try InputLogRecorder.i.startDefaultSession()
            updateInputLoggingMenuItem()
            Log.i("Input logging started: \(url.path)")
        } catch {
            updateInputLoggingMenuItem()
            Log.i("Failed to start input logging: \(error)")
        }
    }

    override func inputControllerWillClose() {
        Log.i("★★TcodeInputController: inputControllerWillClose self=\(ObjectIdentifier(self))")
        closeCandidateSelection()
        super.inputControllerWillClose()
    }

    /// 共有候補ウィンドウを使っている交ぜ書き選択モードがあれば閉じる。
    /// 自分が表示していない場合は、他のコントローラの表示を隠さないよう何もしない。
    private func closeCandidateSelection() {
        for m in Array(modeStack) {
            if let selection = m as? MazegakiSelectionMode {
                selection.cancel()
            }
        }
    }

    override func activateServer(_ sender: Any!) {
        Log.i("★activate self=\(ObjectIdentifier(self))")
        // 共有ウィンドウなので、アクティブになるたびに選択キー設定を反映する
        setupCandidateWindow()
        super.activateServer(sender)
    }
    
    override func deactivateServer(_ sender: Any!) {
        Log.i("★deactivate")
        closeCandidateSelection()
        // deactivate時にpendingKakuteiがあれば受容する
        if let pending = mode as? PendingKakuteiMode {
            Log.i("deactivate: accepting pendingKakutei")
            _ = pending.accept()
        }
        // バイグラム・ストリーム両方の連続性を断つ
        InputStats.i.recordNonStrokeEvent()
        InputStats.i.recordStreamEndEvent()
        // Force a write on deactivate (user action / IME switch)
        InputStats.i.writeStatsToFile(force: true)
        super.deactivateServer(sender)
    }
    
    func setupCandidateWindow() {
        // UserConfigsから候補選択キーを取得してVirtual Key Codeに変換
        let configKeys = UserConfigs.i.ui.candidateSelectionKeys
        let keyMap: [String: Int] = [
            // アルファベット a-z
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
            "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
            "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
            "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
            "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            // 数字 0-9
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
            "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            // 記号
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal,
            "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            "'": kVK_ANSI_Quote, ";": kVK_ANSI_Semicolon,
            ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
        ]
        let selectionKeys = configKeys.compactMap { keyMap[$0] }
        candidateWindow.setSelectionKeys(selectionKeys)
    }
    
    func wrapClient() -> ContextClient {
        let textInput = self.client()!
        let bid = textInput.bundleIdentifier()
        var wrappedClient: ContextClient = ClientWrapper(textInput, bid)
        // モードごとにclientに機能を追加する
        for m in modeStack.reversed() {
            wrappedClient = m.wrapClient(wrappedClient)
        }
        return wrappedClient
    }
    
    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let client = sender as? IMKTextInput else {
            return false
        }
        if modeStack.isEmpty {
            pushMode(TcodeMode())
        }
        Log.i("handle: client=\(type(of: client))")
        Log.i("  modeStack=\(modeStack)")
        // 除外アプリケーションでは変換しないでそのまま入力する
        let bid = client.bundleIdentifier()
        Log.i("  client.bundleIdentifier=\(bid ?? "nil")")
        let excludedApps = UserConfigs.i.system.excludedApplications
        let bundleId = bid
        if bundleId != nil && excludedApps.contains(bundleId!) {
            return false
        }
        
        let inputEvent = Translator.translate(event: event)
        InputLogRecorder.i.recordKeyInput(inputEvent)

        // directモードではそのまま入力にする
        if inputMode == .direct {
            // Ctrl-' でtcodeモードに切り替える
            if inputEvent.type == .control_punct && inputEvent.text == "'" {
                setInputMode(.tcode)
                return true // processed
            }
            // Ctrl-, は無視する
            if inputEvent.type == .control_punct && inputEvent.text == "," {
                return true // processed
            }
            
            // かな/英数は無視する
            if inputEvent.type == .japanese {
                return true // processed
            }
            InputLogRecorder.i.record(type: "passthrough", fields: ["reason": "directMode"])
            return false
        }
        
        let wrappedClient = wrapClient()
        // Log.i("wrappedClient: \(type(of:wrappedClient))")
        // backspaceIgnoreがある間は、キャンセル用と見なさない
        if (inputEvent.type == .delete && backspaceIgnore > 0) {
            backspaceIgnore -= 1
            Log.i("Ignore Backspace. Expecting \(backspaceIgnore) more")
            return false
        }

        // 最新のモードから順にイベント処理のチャンスを与える
        for m in Array(modeStack) { // 念のためコピーしてから順に利用
            // Log.i("calling mode \(type(of:m)).handle")
            let handleResult = m.handle(inputEvent, client: wrappedClient)
            // Log.i(" handle returned: \(handleResult)")
            switch handleResult {
            case .forward: continue
            case .passthrough:
                InputLogRecorder.i.record(type: "passthrough", fields: ["reason": "modeForward"])
                return false
            case .processed: return true
            }
        }
        // どのモードでも処理しなかったのでクライアントにゆだねる
        InputLogRecorder.i.record(type: "passthrough", fields: ["reason": "unhandled"])
        return false
    }
    
    override func candidates(_ sender: Any!) -> [Any]! {
        if let modeWithCandidates = mode as? ModeWithCandidates {
            let ret = modeWithCandidates.candidates(sender)
            Log.i("TcodeInputController.candidates: returns \(ret!)")
            return ret
        } else {
            Log.i("*** TcodeInputController.candidates: called for non-ModeWithCandidates???")
            return []
        }
    }
    
    override func candidateSelected(_ candidateString: NSAttributedString!) {
        Log.i("TcodeInputController.candidateSelected: \(candidateString.string)")
        if let modeWithCandidates = mode as? ModeWithCandidates {
            if self.client() != nil {
                modeWithCandidates.candidateSelected(candidateString, client: wrapClient())
                // 候補確定はバイグラム連続性を断つ（ストリームはMazegaki側のrecordKakuteiで管理）
                InputStats.i.recordNonStrokeEvent()
            } else {
                Log.i("*** TcodeInputController.candidateSelected: client is not IMKTextInput???")
            }
        } else {
            Log.i("*** TcodeInputController.candidateSelected: called for non-ModeWithCandidates???")
        }
    }
    
    override func candidateSelectionChanged(_ candidateString: NSAttributedString!) {
        Log.i("TcodeInputController.candidateSelectionChanged: \(candidateString.string)")
        if let modeWithCandidates = mode as? ModeWithCandidates {
            modeWithCandidates.candidateSelectionChanged(candidateString)
        } else {
            Log.i("*** TcodeInputController.candidates: called for non-ModeWithCandidates???")
        }
    }
 
    var mode: Mode {
        get {
            if modeStack.isEmpty {
                pushMode(TcodeMode())
            }
            return modeStack.first!
        }
    }
    func pushMode(_ mode: Mode) {
        Log.i("TcodeInputController.pushMode: \(mode)")
        modeStack = [mode] + modeStack
        mode.setController(self)
        InputLogRecorder.i.recordModeChanged(String(describing: type(of: mode)), transition: "pushed")
        // モード切替はバイグラム・ストリーム両方の連続性を断つ
        InputStats.i.recordNonStrokeEvent()
        InputStats.i.recordStreamEndEvent()
    }
    func popMode(_ mode: Mode) {
        if let index = modeStack.firstIndex(where: { $0 === mode }) {
            modeStack.remove(at: index)
            InputLogRecorder.i.recordModeChanged(String(describing: type(of: self.mode)), transition: "popped")
            // モード切替はバイグラム・ストリーム両方の連続性を断つ
            InputStats.i.recordNonStrokeEvent()
            InputStats.i.recordStreamEndEvent()
        }
    }
    func getActiveMode(of targetClass: Mode.Type) -> Mode? {
        return modeStack.first { type(of: $0) == targetClass }
    }

    override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
        Log.i("TcodeInputController.setValue: value=\(value ?? "nil") tag=\(tag) sender=\(sender!)")
        if let value = value as? String {
            let mode = InputModeId.idToInputMode(value)
            setInputMode(mode)
        }
        super.setValue(value, forTag: tag, client: sender)
    }
    
    func setInputMode(_ mode: InputMode) {
        Log.i("TcodeInputController.setInputMode: \(mode)")
        let oldmode = self.inputMode
        self.inputMode = mode
        switch modeStack.first {
        case is TcodeMode:
            if mode == .zenkaku {
                _ = ZenkakuModeAction().execute(client: wrapClient(), mode: modeStack.first!, controller: self)
            }
            if mode == .hankana {
                _ = HankanaModeAction().execute(client: wrapClient(), mode: modeStack.first!, controller: self)
            }
            break
        case is ZenkakuMode:
            if mode != .zenkaku {
                popMode(modeStack.first!)
            }
            break
        case is HankanaMode:
            if mode != .hankana {
                popMode(modeStack.first!)
            }
            break
        default:
            break
        }
        
        if oldmode != mode {
            InputLogRecorder.i.recordModeChanged(String(describing: mode), transition: "selected")
            if let client = self.client() {
                let input = client as IMKTextInput
                let id = InputModeId.inputModeToId(mode)
                input.selectMode(id)
            }
        }
    }
}
