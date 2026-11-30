import io, sys, os

parts = ['vylog.asm','vylog_lex.asm','vylog_engine.asm','vylog_engine2.asm',
         'vylog_io.asm','vylog_opt.asm','vylog_verify.asm','vylog_hl.asm','vylog_jit.asm','vylog_simd.asm','vylog_prof.asm','vylog_gpu.asm','vylog_float.asm','vylog_fexpr.asm','vylog_fconst.asm','vylog_aot.asm','vylog_data.asm','vylog_hldata.asm','vylog_shared.asm']
out = io.StringIO()
for p in parts:
    path = os.path.join('src', p)
    if not os.path.exists(path):
        print('missing', path); sys.exit(1)
    out.write(open(path, encoding='utf-8').read())
    out.write('\n')
open('src/vylog_all.asm','w',encoding='utf-8').write(out.getvalue())
print('ok', len(out.getvalue()))
