import { renderToString } from '@builder.io/qwik/server';
import { manifest } from '@qwik-client-manifest';
import Root from './root';

export async function renderStatic(count = 1) {
  return renderToString(<Root count={count} />, {
    manifest,
    containerAttributes: { lang: 'en' },
  });
}
