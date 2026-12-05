import { defineConfig } from 'astro/config';
import solidJs from '@astrojs/solid-js';
import preact from '@astrojs/preact';
import svelte from '@astrojs/svelte';

export default defineConfig({
  integrations: [
    solidJs({ include: ['**/SolidCounter*.jsx', '**/Counter.jsx'] }),
    preact({ include: ['**/PreactCounter*.jsx'] }),
    svelte(),
  ],
});
