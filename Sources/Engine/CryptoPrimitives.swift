import Foundation
import CryptoKit

/// 纯 Swift 精确实现墨澜 v2.4.0 中 `baimusic QQ` 后端的加密通信协议：
/// 1. 魔改 AES S-Box 单轮 CBC 块加密（padLen ^ 0x5A 填充）
/// 2. HMAC-SHA256 请求头签名 (`X-Sig`)
/// 3. RC4 流密码解密响应体 `body.d`
enum BaiMusicCrypto {
    private static let standardSBox: [UInt8] = [
        99,124,119,123,242,107,111,197,48,1,103,43,254,215,171,118,
        202,130,201,125,250,89,71,240,173,212,162,175,156,164,114,192,
        183,253,147,38,54,63,247,204,52,165,229,241,113,216,49,21,
        4,199,35,195,24,150,5,154,7,18,128,226,235,39,178,117,
        9,131,44,26,27,110,90,160,82,59,214,179,41,227,47,132,
        83,209,0,237,32,252,177,91,106,203,190,57,74,76,88,207,
        208,239,170,251,67,77,51,133,69,249,2,127,80,60,159,168,
        81,163,64,143,146,157,56,245,188,182,218,33,16,255,243,210,
        205,12,19,236,95,151,68,23,196,167,126,61,100,93,25,115,
        96,129,79,220,34,42,144,136,70,238,184,20,222,94,11,219,
        224,50,58,10,73,6,36,92,194,211,172,98,145,149,228,121,
        231,200,55,109,141,213,78,169,108,86,244,234,101,122,174,8,
        186,120,37,46,28,166,180,198,232,221,116,31,75,189,139,138,
        112,62,181,102,72,3,246,14,97,53,87,185,134,193,29,158,
        225,248,152,17,105,217,142,148,155,30,135,233,206,85,40,223,
        140,161,137,13,191,230,66,104,65,153,45,15,176,84,187,22
    ]

    private static let modifiedSBox: [UInt8] = {
        var box = standardSBox
        let swaps: [(Int, Int)] = [(0, 99), (82, 120), (160, 224), (27, 212)]
        for (a, b) in swaps {
            box.swapAt(a, b)
        }
        return box
    }()

    private static let blockKey: [UInt8] = [75,114,154,243,29,136,197,7,190,52,97,170,9,85,226,124]
    private static let blockIV: [UInt8]  = [63,145,109,4,186,39,204,88,20,249,139,224,114,74,214,1]
    private static let rc4Key: [UInt8]   = [156,78,113,178,218,56,6,245,131,204,26,71,41,232,93,191]
    private static let hmacKey: [UInt8]  = [90,31,142,60,183,146,100,13,250,72,21,123,227,201,42,134]

    /// 单轮魔改 S-Box CBC 加密并输出 Base64
    static func encryptPayload(_ plainText: String) -> String {
        let input = Array(plainText.utf8)
        let padLen = 16 - (input.count % 16)
        let padByte = UInt8(padLen ^ 90)
        var padded = input
        padded.append(contentsOf: repeatElement(padByte, count: padLen))

        var iv = blockIV
        var output = [UInt8](repeating: 0, count: padded.count)

        var offset = 0
        while offset < padded.count {
            var state = [UInt8](repeating: 0, count: 16)
            for i in 0..<16 {
                state[i] = padded[offset + i] ^ iv[i]
            }
            for i in 0..<16 {
                state[i] = modifiedSBox[Int(state[i])]
            }
            for i in 0..<16 {
                state[i] ^= blockKey[i]
            }
            var shifted = [UInt8](repeating: 0, count: 16)
            for r in 0..<4 {
                for c in 0..<4 {
                    shifted[r * 4 + c] = state[r * 4 + (c + r) % 4]
                }
            }
            for i in 0..<16 {
                output[offset + i] = shifted[i]
                iv[i] = shifted[i]
            }
            offset += 16
        }

        return Data(output).base64EncodedString()
    }

    /// 计算 `X-Sig` 请求头（HMAC-SHA256 64 位小写 Hex）
    static func signBase64Body(_ base64Body: String) -> String {
        let key = SymmetricKey(data: Data(hmacKey))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(base64Body.utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// RC4 解密 Base64 密文为 UTF-8 明文
    static func decryptResponse(_ base64Cipher: String) -> String? {
        guard let cipherData = Data(base64Encoded: base64Cipher) else { return nil }
        let cipher = Array(cipherData)
        var s = Array(0..<256).map { UInt8($0) }
        var j = 0
        for i in 0..<256 {
            j = (j + Int(s[i]) + Int(rc4Key[i % rc4Key.count])) & 255
            s.swapAt(i, j)
        }
        var out = [UInt8](repeating: 0, count: cipher.count)
        var i = 0
        j = 0
        for idx in 0..<cipher.count {
            i = (i + 1) & 255
            j = (j + Int(s[i])) & 255
            s.swapAt(i, j)
            let k = s[(Int(s[i]) + Int(s[j])) & 255]
            out[idx] = cipher[idx] ^ k
        }
        return String(bytes: out, encoding: .utf8)
    }
}
