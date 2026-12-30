import { resolve } from 'node:path';
import { defineConfig } from 'vite';

export default defineConfig({
  root: resolve(process.cwd(), 'interface'),
  base: './',
  envDir: process.cwd(),
  publicDir: false,
  build: {
    outDir: resolve(process.cwd(), 'dist'),
    emptyOutDir: true,
    rollupOptions: {
      input: resolve(process.cwd(), 'interface/BioSource_VN_final.html')
    }
  }
});
