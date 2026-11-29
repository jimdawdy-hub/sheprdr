import { defineConfig, enforceTdd } from '@nizos/probity'

export default defineConfig({
  rules: [
    {
      files: [
        'app/Sheprdr/**/*.swift',
        'bridges/*/**/*.{c,cc,cpp,h,hpp,m,mm}',
        'cliphub/**/*.go',
        '!app/Sheprdr/Shell/Layout/**',
        '!**/Tests/**',
        '!**/tests/**',
        '!**/*_test.go',
        '!**/.build/**',
        '!**/build/**',
        '!**/vendor/**',
      ],
      rules: [enforceTdd()],
    },
  ],
})
