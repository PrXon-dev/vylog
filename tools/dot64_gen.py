import io

P = r'D:\Coding\System\VylogNew\src\vylog_simd.asm'
d = io.open(P, encoding='utf-8', newline='').read()

start = d.index('k_dot64:')
# 找到该函数结尾的 "        ret" 之后
end = d.index(';---------------------------------------------------------------------\n;  k_addv', start)

NL = '\r\n' if '\r\n' in d[start:start+600] else '\n'

body = [
';---------------------------------------------------------------------\r',
';  k_dot64: rax = sum(a[i]*b[i])\r',
';\r',
';  AVX2 没有 64x64->64 的乘法（那是 AVX-512 的 vpmullq），所以积由三个\r',
';  32x32->64 的部分积拼出来：\r',
';      a*b = alo*blo + ((alo*bhi + ahi*blo) << 32)\r',
';  vpmuludq 只读每个 lane 的低 32 位，正好是要的 lo/hi 拆法。\r',
';\r',
';  每轮 32 个元素：8 个独立累加器。理由和 k_sum64 一样——\r',
';  vpaddq 延迟 1、吞吐 2/周期，但要打满吞吐得让在途加法数达到\r',
';  延迟×吞吐；4 路时部分积那条链会卡住，实测就是输给 numba 的那 1.4x。\r',
';---------------------------------------------------------------------\r',
'k_dot64:\r',
'        mov     rcx, [rdx+D_A]\r',
'        lea     rcx, [r8+rcx*8]\r',
'        mov     r9, [rdx+D_B]\r',
'        lea     r9, [r8+r9*8]\r',
'        mov     r10, [rdx+D_N]\r',
'        vpxor   ymm0, ymm0, ymm0\r',
'        vpxor   ymm1, ymm1, ymm1\r',
'        vpxor   ymm2, ymm2, ymm2\r',
'        vpxor   ymm3, ymm3, ymm3\r',
'        mov     r11, r10\r',
'        shr     r11, 5\r',
'        jz      .tail\r',
'.loop:\r',
]

for k in range(8):
    off = k * 32
    body += [
        '        vmovdqu ymm8, [rcx+%d]\r' % off,
        '        vmovdqu ymm9, [r9+%d]\r' % off,
        '        vmovdqa ymm10, ymm8\r',
        '        vpsrlq  ymm10, ymm10, 32\r',
        '        vmovdqa ymm11, ymm9\r',
        '        vpsrlq  ymm11, ymm11, 32\r',
        '        vpmuludq ymm12, ymm8, ymm9\r',
        '        vpmuludq ymm13, ymm10, ymm9\r',
        '        vpmuludq ymm14, ymm8, ymm11\r',
        '        vpaddq  ymm13, ymm13, ymm14\r',
        '        vpsllq  ymm13, ymm13, 32\r',
        '        vpaddq  ymm12, ymm12, ymm13\r',
        '        vpaddq  ymm%d, ymm%d, ymm12\r' % (k, k),
    ]

body += [
    '        add     rcx, 256\r',
    '        add     r9, 256\r',
    '        dec     r11\r',
    '        jnz     .loop\r',
    '        vpaddq  ymm0, ymm0, ymm1\r',
    '        vpaddq  ymm2, ymm2, ymm3\r',
    '        vpaddq  ymm4, ymm4, ymm5\r',
    '        vpaddq  ymm6, ymm6, ymm7\r',
    '        vpaddq  ymm0, ymm0, ymm2\r',
    '        vpaddq  ymm4, ymm4, ymm6\r',
    '        vpaddq  ymm0, ymm0, ymm4\r',
    '.tail:\r',
    '        vextracti128 xmm1, ymm0, 1\r',
    '        vpaddq  xmm0, xmm0, xmm1\r',
    '        vpshufd xmm1, xmm0, 01001110b\r',
    '        vpaddq  xmm0, xmm0, xmm1\r',
    '        vmovq   rax, xmm0\r',
    '        mov     r11, r10\r',
    '        and     r11, 31\r',
    '        jz      .done\r',
    '.rem:   mov     rdx, [rcx]\r',
    '        imul    rdx, [r9]\r',
    '        add     rax, rdx\r',
    '        add     rcx, 8\r',
    '        add     r9, 8\r',
    '        dec     r11\r',
    '        jnz     .rem\r',
    '.done:  vzeroupper\r',
    '        ret\r',
    '\r',
    '\r',
]

new = ''.join(body)
d = d[:start] + new + d[end:]
io.open(P, 'w', encoding='utf-8', newline='').write(d)
print('k_dot64 rewritten, new len', len(new))
