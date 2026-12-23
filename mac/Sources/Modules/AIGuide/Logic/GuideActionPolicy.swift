import Foundation

/// 哪些操作不许、哪些每次都要问（docs/ai-guide/ACTIONS.md §2）。纯逻辑，进 BaoboxTests。
/// 有意只留最要紧的几条（2026-12-21 用户定：先不加太多限制）。靠名字认会漏，它是授权之外多的一道，不是保证。
enum GuideActionPolicy {
    enum Verdict: Equatable {
        case allowed
        case confirm
        case forbidden(String)
    }

    /// 系统设置里不许动的页（窗口标题就是页名）。
    private static let protectedPanes = ["privacy", "password", "隐私", "密码", "隱私", "密碼"]

    static func hasProtectedPages(_ bundleID: String) -> Bool { bundleID.lowercased() == "com.apple.systempreferences" }

    /// 不许操作这个 App（或它现在这一页）的理由；nil = 可以。读不到页名就当不许。
    static func appRefusal(bundleID: String, windowTitle: String?) -> String? {
        let title = (windowTitle ?? "").lowercased()
        if hasProtectedPages(bundleID), title.isEmpty || protectedPanes.contains(where: title.contains) {
            return "Baobox does not operate this page of System Settings. Use point and let the user do it."
        }
        return nil
    }

    /// 坐标落在这上面，点的多半就是它：控件，或者短短一行字（长句子里碰巧有「发送」不算）。
    static func isPressable(name: String, role: String) -> Bool {
        role == "AXStaticText" ? name.count <= 24 : ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXImage", "AXCell"].contains(role)
    }

    static func click(name: String?, role: String, right: Bool = false) -> Verdict {
        // 输入框点一下只是把光标放进去；名字常是提示语（「发送给…」）。密码框也能点：密码管理器的填充菜单要点了才出来。
        if TextInsertionPolicy.textRoles.contains(role) { return .allowed }
        // 右键点一个文件（「付款单.pdf」）只会弹出菜单，点里面那项时再问。按钮、菜单项用右键也可能触发，照问。
        if right, ["AXRow", "AXCell", "AXGroup", "AXImage", "AXStaticText"].contains(role) { return .allowed }
        return isRisky(name ?? "") ? .confirm : .allowed
    }

    static func type(role: String, secure: Bool) -> Verdict {
        if secure { return .forbidden("Baobox never types into password fields. Click the field and use the password manager's suggestion, or ask the user to fill it in.") }
        return TextInsertionPolicy.textRoles.contains(role) ? .allowed
            : .forbidden("This is not a text field. Click it first, look again and use the field.")
    }

    /// 光标在哪儿看不准：不是认得的输入框，也不是明摆着不能打字的东西（邮件正文、自己画的编辑区）。
    /// 打字走粘贴，落空了也不会触发快捷键，所以让它试，由 AI 核对。
    static func maybeText(role: String, secure: Bool) -> Bool {
        !secure && !TextInsertionPolicy.textRoles.contains(role) && !notTextRoles.contains(role)
    }

    private static let notTextRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXMenu", "AXLink", "AXImage",
        "AXSlider", "AXTable", "AXOutline", "AXList", "AXBrowser", "AXRow", "AXCell", "AXTabGroup", "AXToolbar",
    ]

    /// 回车就发出去的 App。
    private static let sendsOnReturn: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.alibaba.dingtalkmac", "com.tencent.xinwechat", "com.tencent.weworkmac", "com.tencent.qq", "com.apple.mobilesms",
        "com.microsoft.teams2", "com.hnc.discord", "ru.keepcoder.telegram", "net.whatsapp.whatsapp", "jp.naver.line.mac", "com.electron.lark",
    ]

    /// `inPassword`：键盘焦点此刻在密码框里。
    static func press(_ key: GuideKey, inPassword: Bool, bundleID: String) -> Verdict {
        // 登录要用到回车、Tab、方向键（选填充建议）和 ⌘V（粘密码管理器复制的）；打字的键不行。
        if inPassword, !key.command, key.name.count == 1 || key.name == "space" {
            return .forbidden("The cursor is in a password field. Baobox does not type passwords; use the password manager or ask the user.")
        }
        if key.name == "delete", key.command { return .confirm }
        return key.name == "return" && sendsOnReturn.contains(bundleID.lowercased()) ? .confirm : .allowed
    }

    /// 菜单里的这几项管的是选中的东西，弹窗里可以写上选中的是谁。「清倒废纸篓」「删除信箱…」管的是别的，不能跟着写。
    static func actsOnSelection(menuItem name: String) -> Bool {
        ["delete", "delete immediately", "move to trash", "move to bin", "删除", "立即删除", "移到废纸篓", "刪除", "立即刪除", "丟到垃圾桶", "移到垃圾桶"]
            .contains(name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ….")))
    }

    /// 点到 `clicks` 这一步，菜单里那一项的许可还留不留。用户点「允许」时菜单收起了，得重新打开：和允许时那几下（`approved`）从头一样才留。
    /// 再往前点过的不能跟着重来：「下一条 → 更多」再点一遍，就是另一条了。
    static func isReopening(_ clicks: [String], approved: [String]) -> Bool { !clicks.isEmpty && approved.starts(with: clicks) }

    /// 网页表单里按回车等于点提交：旁边这些按钮里有没有撤不回来的，有就返回它的名字。删除类不算，回车不会触发它们。
    /// 登录框（旁边有密码框）里光叫「提交」的不问；「付款」照样问。
    static func submitButton(among names: [String], hasPassword: Bool) -> String? {
        names.first { name in
            guard isRisky(name, words: submitWords, chinese: submitChinese) else { return false }
            return !(hasPassword && loginNames.contains(name.lowercased().trimmingCharacters(in: .whitespaces)))
        }
    }

    private static let loginNames: Set<String> = ["submit", "提交"]
    private static let submitWords: Set<String> = ["send", "pay", "buy", "purchase", "checkout", "post", "publish", "submit"]
    private static let submitChinese = ["发送", "付款", "支付", "购买", "下单", "转账", "发布", "提交", "傳送", "購買", "轉帳", "發佈"]

    /// 搜索、筛选框：回车只是查一下。
    static func isSearch(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["search", "filter", "搜索", "搜尋", "查找", "筛选", "篩選"].contains(where: lower.contains)
    }

    // MARK: - 撤不回来的动作：删除、发送、付款、发布、提交

    private static let riskyWords: Set<String> = ["delete", "erase", "trash", "send", "pay", "buy", "purchase", "checkout", "post", "publish", "submit"]
    private static let riskyChinese = ["删除", "抹掉", "清空", "清倒", "废纸篓", "发送", "付款", "支付", "购买", "下单", "转账", "发布", "提交",
                                       "刪除", "垃圾桶", "傳送", "購買", "轉帳", "發佈"]

    static func isRisky(_ name: String) -> Bool { isRisky(name, words: riskyWords, chinese: riskyChinese) }

    private static func isRisky(_ name: String, words: Set<String>, chinese: [String]) -> Bool {
        let lower = name.lowercased()
        // 英文按整词比：Sender 不算。
        return lower.split { !$0.isLetter }.contains { words.contains(String($0)) } || chinese.contains(where: lower.contains)
    }
}
