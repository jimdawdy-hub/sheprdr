import { defineConfig, enforceTdd } from '@nizos/probity'

export default defineConfig({
  rules: [
    {
      files: [
        'app/Sheprdr/**/*.swift',
        'bridges/*/**/*.{c,cc,cpp,h,hpp,m,mm}',
        'cliphub/**/*.{go,c,h,m}',
        '!app/Sheprdr/Shell/Layout/**',
        '!**/Tests/**',
        '!**/tests/**',
        '!**/*_test.go',
        '!cliphub/**/testdata/**',
        '!cliphub/internal/linuxclip/wayland/data-control.{c,h}',
        '!**/.build/**',
        '!**/build/**',
        '!**/vendor/**',
      ],
      rules: [enforceTdd()],
    },
  ],
})
