import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import path from 'path'

// 部署到 GitHub Pages 时站点位于 https://<user>.github.io/vylog/
// 本地 dev 仍然在根路径，否则每次都要敲 /vylog/ 才能看
export default defineConfig(({ command }) => ({
  base: command === 'build' ? '/vylog/' : '/',
  plugins: [react()],
  resolve: {
    alias: { '@': path.resolve(__dirname, './src') },
  },
}))
