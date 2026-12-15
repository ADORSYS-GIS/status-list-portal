import { expect, test } from 'vitest';
import { render } from 'vitest-browser-svelte';

import Footer from './Footer.svelte';

const LEGAL = {
  terms: 'https://portal.example.com/terms',
  privacyNotice: 'https://portal.example.com/privacy',
  imprint: 'https://portal.example.com/imprint',
};

test('legal document links appear when their URLs are available', async () => {
  const screen = await render(Footer, { legal: LEGAL });
  const footer = screen.getByRole('contentinfo');

  await expect
    .element(footer.getByRole('link', { name: 'Terms of use' }))
    .toHaveAttribute('href', LEGAL.terms);
  await expect
    .element(footer.getByRole('link', { name: 'Privacy notice' }))
    .toHaveAttribute('href', LEGAL.privacyNotice);
  await expect
    .element(footer.getByRole('link', { name: 'Imprint' }))
    .toHaveAttribute('href', LEGAL.imprint);
});
