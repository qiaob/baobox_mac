import Foundation

/// 哪些操作不许、哪些每次都要问（docs/ai-guide/ACTIONS.md §2）。纯逻辑，进 BaoboxTests。
/// 有意只留最要紧的几条（2026-12-21 用户定：先不加太多限制）。靠名字认会漏，它是授权之外多的一道，不是保证。
enum GuideActionPolicy {
    enum Verdict: Equatable {
        case allowed
        case confirm
        case forbidden(String)
    }

    private static let passwordManagers = ["com.apple.passwords", "com.apple.keychainaccess", "com.1password.", "com.agilebits.", "com.bitwarden.", "org.keepassxc."]
    /// 系统设置里不许动的页（窗口标题就是页名）。
    private static let protectedPanes = ["privacy", "password", "隐私", "密码", "隱私", "密碼"]

    /// 不许操作这个 App（或它现在这一页）的理由；nil = 可以。
    static func appRefusal(bundleID: String, windowTitle: String?) -> String? {
        let id = bundleID.lowercased()
        if TextInsertionPolicy.terminalBundleIDs.contains(where: { $0.lowercased() == id }) {
            return "Baobox never operates terminals: typing there means running commands. Use your own shell tool if you have one."
        }
        if passwordManagers.contains(where: id.hasPrefix) { return "Baobox never operates password managers." }
        let title = (windowTitle ?? "").lowercased()
        if id == "com.apple.systempreferences", protectedPanes.contains(where: title.contains) {
            return "Baobox does not operate this page of System Settings. Use point and let the user do it."
        }
        return nil
    }

    static func click(name: String?, role: String, secure: Bool) -> Verdict {
        if secure { return .forbidden("Baobox never touches password fields. Ask the user to fill it in.") }
        // 输入框点一下只是把光标放进去；名字常是提示语（「发送给…」）。
        if TextInsertionPolicy.textRoles.contains(role) { return .allowed }
        return isRisky(name ?? "") ? .confirm : .allowed
    }

    static func type(role: String, secure: Bool) -> Verdict {
        if secure { return .forbidden("Baobox never types into password fields. Ask the user to fill it in.") }
        return TextInsertionPolicy.textRoles.contains(role) ? .allowed
            : .forbidden("This is not a text field. Click it first, look again and use the field.")
    }

    /// 回车就发出去的 App。
    private static let sendsOnReturn: Set<String> = [
        "com.tinyspeck.slackmacgap", "com.alibaba.dingtalkmac", "com.tencent.xinwechat", "com.tencent.weworkmac", "com.tencent.qq", "com.apple.mobilesms",
        "com.microsoft.teams2", "com.hnc.discord", "ru.keepcoder.telegram", "net.whatsapp.whatsapp", "jp.naver.line.mac", "com.electron.lark",
    ]

    /// `inPassword`：键盘焦点此刻在密码框里。
    static func press(_ key: GuideKey, inPassword: Bool, bundleID: String) -> Verdict {
        if inPassword { return .forbidden("The cursor is in a password field. Baobox never presses keys there.") }
        if key.name == "delete", key.command { return .confirm }
        return key.name == "return" && sendsOnReturn.contains(bundleID.lowercased()) ? .confirm : .allowed
    }

    // MARK: - 撤不回来的动作：删除、发送、付款、发布、提交

    private static let riskyWords: Set<String> = ["delete", "erase", "trash", "send", "pay", "buy", "purchase", "checkout", "post", "publish", "submit"]
    private static let riskyChinese = ["删除", "抹掉", "清空", "清倒", "废纸篓", "发送", "付款", "支付", "购买", "下单", "转账", "发布", "提交",
                                       "刪除", "垃圾桶", "傳送", "購買", "轉帳", "發佈"]

    static func isRisky(_ name: String) -> Bool {
        let lower = name.lowercased()
        // 英文按整词比：Sender 不算。
        return lower.split { !$0.isLetter }.contains { riskyWords.contains(String($0)) } || riskyChinese.contains(where: lower.contains)
    }
}
