"""生成 f64 位模式常量表（FASM 的 dq 序列），供编译器折叠浮点立即数。

输出到 src/vylog_fconst.asm，被 vylog_hl.asm 引用。
只覆盖「常见且能用十进制短写表达」的常量；找不到就退回
「编译期不管，运行时 fldi 装一个槽」。
"""
import struct

# 常见常量：十进制字面量 -> 变量名
TABLE = {
    "0": "fc_0", "1": "fc_1", "2": "fc_2", "3": "fc_3", "4": "fc_4",
    "5": "fc_5", "10": "fc_10", "100": "fc_100", "1000": "fc_1000",
    "0.5": "fc_half", "0.25": "fc_quarter", "0.1": "fc_tenth",
    "0.01": "fc_hundredth", "2.5": "fc_2p5", "6.28": "fc_two_pi",
    "3.14": "fc_pi_lo", "1.5": "fc_1p5", "1000000": "fc_1e6",
    "1000000000": "fc_1e9",
}


def bits(text):
    return struct.unpack("<Q", struct.pack("<d", float(text)))[0]


lines = ["; 由 tools/gen_fconst.py 生成。请勿手改。",
         "; 浮点立即数以「位模式」形式进格子：一格 faddi 就够，不需要",
         "; 先用一个槽装常量。这里只列编译器认得的常量。", ""]
for text, name in TABLE.items():
    lines.append("%-12s dq 0x%016X      ; %s" % (name, bits(text), text))

lines.append("")
lines.append("%-12s = %d" % ("FC_TABLE_N", len(TABLE)))

open("src/vylog_fconst.asm", "w", encoding="utf-8", newline="").write("\r\n".join(lines) + "\r\n")
print("wrote src/vylog_fconst.asm,", len(TABLE), "constants")
