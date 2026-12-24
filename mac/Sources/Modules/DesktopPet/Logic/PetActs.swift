import Foundation

/// 素材库的动作怎么用（docs/desktop-pet/MOTIONS.md §3）：哪些顶替 App 原来的同名动作，哪些编成一段一段的表演。
enum PetActs {
    /// 直接顶替的：素材库的片段名 → App 里的片段名。
    static let replacements: [String: String] = [
        "Idle": "idle", "Walk": "walk", "Run": "run", "Wave": "wave", "Bow": "bow", "Dance": "dance",
        "Cheer": "cheer", "Nod": "nod", "Jump": "jump",
    ]

    /// 待着时偶尔做的事（同一个名字写几遍 = 循环几遍）。
    static let daily: [[String]] = [
        ["ReadBook", "ReadBook"],
        ["PhoneText", "PhoneText", "PhoneText", "PhoneText"],
        ["PlayGuitar", "PlayGuitar", "PlayGuitar", "PlayGuitar", "PlayGuitar"],
        ["Sing", "Sing", "Sing"],
        ["UmbrellaIdle", "UmbrellaIdle"],
        ["EatBurger", "EatBurger", "EatBurger"],
        ["DrinkCup"],
    ]

    /// 舞刀弄枪：双击它演一段，待着时偶尔也自己练一段。
    static let weapons: [[String]] = [
        ["SwordDraw", "SwordIdle", "SwordSlash1", "SwordSlash2", "SwordStab", "SwordBlock", "SwordIdle"],
        ["SwordShieldIdle", "ShieldBlock", "ShieldBash", "SwordShieldIdle"],
        ["IaiSlash", "KatanaIdle", "KatanaSlash", "KatanaIdle"],
        ["GreatswordIdle", "GreatswordSlam", "GreatswordSwing", "GreatswordIdle"],
        ["AxeIdle", "AxeSlam", "AxeSwing", "AxeIdle"],
        ["HammerIdle", "HammerSlam", "HammerSwing", "HammerIdle"],
        ["SpearIdle", "SpearThrust", "SpearSweep", "SpearIdle"],
        ["StaffIdle", "StaffSpin", "StaffSpin", "StaffSpin", "StaffStrike", "StaffIdle"],
        ["DaggerIdle", "DaggerCombo", "DaggerCombo", "DaggerIdle"],
        ["BowIdle", "BowShoot", "BowShoot", "BowIdle"],
        ["RifleIdle", "RifleAim", "RifleShoot", "RifleShoot", "RifleShoot", "RifleReload", "RifleIdle"],
        ["ShotgunIdle", "ShotgunShoot", "ShotgunPump", "ShotgunShoot", "ShotgunPump", "ShotgunIdle"],
        ["CrossbowIdle", "CrossbowShoot", "CrossbowIdle"],
        ["PistolAim", "PistolShoot", "PistolShoot", "PistolReload", "PistolAim"],
        ["GrenadeThrow"],
        ["StaffMageIdle", "StaffCast", "StaffMageIdle"],
        ["CastBuff", "CastBlast"],
        ["FistIdle", "Punch", "Uppercut", "Kick", "BlockArms", "DodgeBack", "FistIdle", "Victory"],
    ]

    /// 被戳一下。
    static let poked: [[String]] = [["HitReact"], ["HitStomach"], ["FallBack", "GetUp"], ["Taunt"], ["Shrug"]]
    /// 双击时除了武器还可能做的。
    static let greetings: [[String]] = [["Salute"], ["BaoQuan"], ["Clap"]]
    /// 来通知时除了原来那几种还可能做的。
    static let notified = ["cheer", "Clap", "Salute", "Victory"]
    /// 站着时的小动作。
    static let fidgets = ["Think", "Shrug"]

    /// 会用到的全部素材库片段。
    static var allClips: Set<String> {
        Set(replacements.keys).union((daily + weapons + poked + greetings).flatMap { $0 })
            .union(notified).union(fidgets).subtracting(replacements.values)
    }

    /// 健康提醒、喂食按「坐下 → 捧着喝 / 吃 → 起身」的片段名来要；素材库有真的拿着杯子、汉堡的，用那一段。
    static func modern(_ names: [String], has: (String) -> Bool) -> [String] {
        switch names {
        case ["sit_down", "sit_hold_drink", "stand_up"] where has("DrinkCup"): return ["DrinkCup"]
        case ["sit_down", "sit_hold_eat", "stand_up"] where has("EatBurger"): return ["EatBurger", "EatBurger"]
        default: return names
        }
    }

    /// 连着的同一个名字合成「播几遍」：循环的动作接着转，不用每遍都淡入一次。
    static func steps(_ names: [String]) -> [(name: String, times: Int)] {
        var out: [(name: String, times: Int)] = []
        for name in names {
            if out.last?.name == name { out[out.count - 1].times += 1 } else { out.append((name, 1)) }
        }
        return out
    }
}
