import Foundation

// 本文件由 v8 定稿原型逐字提取生成：PAL / SQ_* / PINECONE 与定稿的 v5 形象逐像素一致，禁止手改。
// 派生帧仅通过 PATCH 最小补丁生成，特效使用独立 FXPAL，不触碰松鼠调色板。

/// 一处补丁：第 r 行、第 c 列起覆盖字符串 s
struct PinePetEdit: Equatable {
    let r: Int
    let c: Int
    let s: String
}

enum PinePetArt {
    /// 松鼠与松果调色板（字符 → 0xRRGGBB；"." 为透明）
    static let palette: [Character: UInt32] = [
        "o": 0x1E1008,
        "d": 0x963F14,
        "m": 0xD96B27,
        "h": 0xF49D4C,
        "c": 0xFCE0B8,
        "e": 0x101218,
        "w": 0xFFFFFF,
        "p": 0xFB7185,
        "n": 0x3A1909,
        "g": 0x34D399,
        "G": 0x059669,
        "b": 0x593014,
        "k": 0x8F5023,
        "l": 0xDF9E5B,
    ]

    /// 22×16 基础表情帧（锁定原版）
    static let baseFrames: [String: [String]] = [
        "SQ_LOOK_CENTER": [
            "..oooo..oo..oo........",
            ".ohhhmoommddmdo.......",
            "ohcchmmdmmmmmdoo......",
            "ohchmmodmmmmmcco......",
            "omhhmmodmmmmccco......",
            ".ommmoodmmmmccmdo.....",
            "..ooo..ommmmcddoo.....",
            ".......odmmmmmmoo.....",
            ".......omhmhhmmmo.....",
            "......oomhmwemmmo.....",
            "......omhmmeepmno.....",
            ".......omhmmmmmo......",
            ".......oommmooo.......",
            "........omdo.omdo.....",
            "........ooo...ooo.....",
            "......................",
        ],
        "SQ_LOOK_LEFT": [
            "..oooo..oo..oo........",
            ".ohhhmoommddmdo.......",
            "ohcchmmdmmmmmdoo......",
            "ohchmmodmmmmmcco......",
            "omhhmmodmmmmccco......",
            ".ommmoodmmmmccmdo.....",
            "..ooo..ommmmcddoo.....",
            ".......odmmmmmmoo.....",
            ".......omhmhhmmmo.....",
            "......oomwemmhmmo.....",
            "......ommeepmhmno.....",
            ".......omhmmmmmo......",
            ".......oommmooo.......",
            "........omdo.omdo.....",
            "........ooo...ooo.....",
            "......................",
        ],
        "SQ_LOOK_RIGHT": [
            "..oooo..oo..oo........",
            ".ohhhmoommddmdo.......",
            "ohcchmmdmmmmmdoo......",
            "ohchmmodmmmmmcco......",
            "omhhmmodmmmmccco......",
            ".ommmoodmmmmccmdo.....",
            "..ooo..ommmmcddoo.....",
            ".......odmmmmmmoo.....",
            ".......omhmhhmmmo.....",
            "......oomhmmwemo......",
            "......omhmmeepmno.....",
            ".......omhmmmmmo......",
            ".......oommmooo.......",
            "........omdo.omdo.....",
            "........ooo...ooo.....",
            "......................",
        ],
        "SQ_BLINK": [
            "..oooo..oo..oo........",
            ".ohhhmoommddmdo.......",
            "ohcchmmdmmmmmdoo......",
            "ohchmmodmmmmmcco......",
            "omhhmmodmmmmccco......",
            ".ommmoodmmmmccmdo.....",
            "..ooo..ommmmcddoo.....",
            ".......odmmmmmmoo.....",
            ".......omhmhhmmmo.....",
            "......oomhmmmmmo......",
            "......omhmooopmno.....",
            ".......omhmmmmmo......",
            ".......oommmooo.......",
            "........omdo.omdo.....",
            "........ooo...ooo.....",
            "......................",
        ],
        "SQ_GUARD": [
            ".oooo...oo..oo........",
            "ohhhmmoommddmdo.......",
            "ohcchmmdmmmmmdoo......",
            "ohchmmodmmmmmccoo.....",
            "omhhmmodmmmmccmdmo....",
            ".ommmoodmmmmccddoo....",
            "..ooo..ommmmccoo......",
            ".......odmmmmmmoo.....",
            ".......omhmhhmmmo.....",
            "......oomhmmwemo......",
            "......omhmmeepmno.....",
            ".......omhmmmmmo......",
            ".......oommmooo.......",
            "........omdo.omdo.....",
            "........ooo...ooo.....",
            "......................",
        ],
        "SQ_SHY_PEEK": [
            "........oo..oo........",
            ".......ommddmdo.......",
            "......ommmmmmdo.......",
            ".....oommmmmmcco......",
            "....ohhhmmmmccco......",
            "...ohcchhmmccmdo......",
            "...ohchhhmmcdooo......",
            "...omhhhhmmmooo.......",
            "....omhchhmwemo.......",
            "....oohchmmeppmo......",
            ".....oohmhmppmo.......",
            "......oommmmmmo.......",
            ".......oommmooo.......",
            "........omdo.omdo.....",
            "........ooo...ooo.....",
            "......................",
        ],
        "SQ_SLEEP": [
            "...oooo.oo..oo........",
            "..ohhhmommddmdo.......",
            ".ohcchmdmmmmmdo.......",
            ".ohchmodmmmmcco.......",
            "..ommmoodmmmccoo......",
            "...ooo.odmmmmmoo......",
            ".......omhmhhmmo......",
            "......oomhmmmmmo......",
            "......omhmooopmo......",
            ".......omhmmmmo.......",
            ".......oommooo........",
            "........odo.odo.......",
            "........oo...oo.......",
            "......................",
            "......................",
            "......................",
        ],
        "SQ_ALERT": [
            "..oooo..oo..oo........",
            ".ohhhmoommddmdo.......",
            "ohcchmmdmmmmmdoo......",
            "ohchmmodmmmmmcco......",
            "omhhmmodmmmmccco......",
            ".ommmoodmmmmccmdo.....",
            "..ooo..ommmmcddoo.....",
            ".......odmmmmmmoo.....",
            "......oomhmwwmmmo.....",
            "......omhmwweemno.....",
            "......omhmwweemno.....",
            ".......omhmppmmmo.....",
            ".......oommmooo.......",
            ".......ommdo.ommdo....",
            ".......omdo...omdo....",
            "........oo.....oo.....",
        ],
        "SQ_CRAWL_A": [
            "..oooo.oo....oo.......",
            ".ohhhmommdddmdo.......",
            "ohcchmmdmmmmmdoo......",
            "ohchmmodmmmmmcco......",
            "omhhmmodmmmmccco......",
            ".ommmoodmmmmccmdo.....",
            "..ooo..ommmmcddoo.....",
            ".......odmmmmmmoo.....",
            ".......omhmhhmmmo.....",
            "......oomhmwemmmo.....",
            "......omhmmeepmno.....",
            ".......omhmmmmmo......",
            ".......oommmooo.......",
            "........omdo.omdo.....",
            "........ooo...ooo.....",
            "......................",
        ],
        "SQ_CRAWL_B": [
            "...oooo..oo..oo.......",
            "..ohhhmommddmdo.......",
            ".ohcchmmdmmmmdoo......",
            ".ohchmmodmmmmcco......",
            ".omhhmmodmmmccmdo.....",
            "..ommmoodmmmccdoo.....",
            "...ooo.ommmmccoo......",
            ".......odmmmmmmoo.....",
            ".......omhmhhmmmo.....",
            "......oomhmwemmmo.....",
            "......omhmmeepmno.....",
            ".......omhmmmmmo......",
            ".......oommmooo.......",
            "........omdo.omdo.....",
            "........ooo...ooo.....",
            "......................",
        ],
    ]

    /// 基础帧固定顺序（用于测试与遍历）
    static let baseFrameNames: [String] = ["SQ_LOOK_CENTER", "SQ_LOOK_LEFT", "SQ_LOOK_RIGHT", "SQ_BLINK", "SQ_GUARD", "SQ_SHY_PEEK", "SQ_SLEEP", "SQ_ALERT", "SQ_CRAWL_A", "SQ_CRAWL_B"]

    /// 11×13 松果（锁定原版）
    static let pinecone: [String] = [
        "...ggbG....",
        "..ggobGG...",
        "...ooloo...",
        "..olkbllo..",
        ".okblklbko.",
        ".olklblblo.",
        ".okblklbko.",
        ".olklblblo.",
        "..okblbko..",
        "..oblklbo..",
        "...okbko...",
        "....obo....",
        ".....o.....",
    ]

    /// 派生喜剧帧：基础帧 + 最小像素补丁
    static let patches: [(name: String, base: String, edits: [PinePetEdit])] = [
        ("EFFORT", "SQ_GUARD", [PinePetEdit(r: 8, c: 7, s: "omhmemmmmo"), PinePetEdit(r: 9, c: 6, s: "oomhmmemmo"), PinePetEdit(r: 10, c: 6, s: "omhmmeppmno"), PinePetEdit(r: 11, c: 7, s: "omhmmmmwo")]),
        ("HAPPY", "SQ_LOOK_CENTER", [PinePetEdit(r: 9, c: 6, s: "oomhmemmmmo"), PinePetEdit(r: 10, c: 6, s: "omhmemepmno")]),
        ("SAD", "SQ_LOOK_CENTER", [PinePetEdit(r: 8, c: 7, s: "omhmmmemmo"), PinePetEdit(r: 9, c: 6, s: "oomhmmmmmmo"), PinePetEdit(r: 10, c: 6, s: "omhmmeepmno"), PinePetEdit(r: 11, c: 7, s: "omhmmmmoo")]),
        ("SLIP", "SQ_ALERT", [PinePetEdit(r: 0, c: 12, s: ".."), PinePetEdit(r: 1, c: 13, s: "o.")]),
        ("HUG", "SQ_GUARD", [PinePetEdit(r: 9, c: 6, s: "oomhmemmmo"), PinePetEdit(r: 10, c: 6, s: "omhmemepmno")]),
    ]

    /// 腮帮逐档鼓圆（第 0 档无补丁）
    static let puff: [[PinePetEdit]] = [
        [],
        [PinePetEdit(r: 9, c: 14, s: "mmmo"), PinePetEdit(r: 10, c: 14, s: "pnmo"), PinePetEdit(r: 11, c: 14, s: "mmo")],
        [PinePetEdit(r: 8, c: 14, s: "mmmo"), PinePetEdit(r: 9, c: 14, s: "mmmmo"), PinePetEdit(r: 10, c: 14, s: "pnmmo"), PinePetEdit(r: 11, c: 13, s: "pmmmo"), PinePetEdit(r: 12, c: 12, s: "ommmo")],
    ]

    /// 嚼动时露出的小门牙
    static let tooth: [PinePetEdit] = [PinePetEdit(r: 11, c: 15, s: "w")]

    static let paw: [String] = ["oo", "ho"]
    static let footDangle: [String] = ["omo", "odo", ".o."]

    /// 特效专用色（不改动松鼠调色板）
    static let fxPalette: [Character: UInt32] = [
        "o": 0x1E1008,
        "W": 0xFFFFFF,
        "k": 0x101218,
        "p": 0xFB7185,
        "r": 0xE0533F,
        "s": 0xB6E8FF,
        "S": 0x3C98E6,
        "q": 0x8CF5A8,
        "Q": 0x1FB75B,
        "Z": 0xA9B8D4,
        "a": 0xFF9F0A,
        "z": 0xFFE59A,
        "y": 0xDF9E5B,
        "b": 0x8F5023,
    ]

    static let fx: [String: [String]] = [
        "DROP": [".S.", "SsS", "SsS", ".S."],
        "QMARK": [".ooooo.", "oWWWWWo", "oWkkkWo", "oWWWkWo", "oWWkWWo", "oWWWWWo", "oWWkWWo", ".ooooo.", ".oo...."],
        "EXCL": [".ooooo.", "oWWWWWo", "oWWkWWo", "oWWkWWo", "oWWkWWo", "oWWWWWo", "oWWkWWo", ".ooooo.", ".oo...."],
        "STAR": ["...o...", "..oqo..", "ooqWqoo", "oqqqqqo", ".oqQqo.", "oqqoqqo", "oo...oo"],
        "MSTAR": ["..o..", ".oqo.", "oqWqo", ".oqo.", "..o.."],
        "HEART": [".oo.oo.", "oWpoppo", "opppppo", ".opppo.", "..opo..", "...o..."],
        "ZED": ["ZZZ", ".Z.", "ZZZ"],
        "CURSOR": ["o......", "oo.....", "oWo....", "oWWo...", "oWWWo..", "oWWWWo.", "oWWWWWo", "oWWWooo", "oWoWo..", "oo.oWo.", "....oo."],
    ]
}
