import { expect, test } from 'vitest';
import { render } from 'vitest-browser-svelte';

import Footer from './Footer.svelte';

const TERMS = {
  version: '2026-10-22',
  url: 'https://portal.example.com/terms',
  privacy_notice_url: 'https://portal.example.com/privacy',
  imprint_url: 'https://portal.example.com/imprint',
};

test('legal document links appear when their URLs are available', async () => {
  const screen = await render(Footer, { terms: TERMS });
  const footer = screen.getByRole('contentinfo');

  await expect
    .element(footer.getByRole('link', { name: 'Terms of use' }))
    .toHaveAttribute('href', TERMS.url);
  await expect
    .element(footer.getByRole('link', { name: 'Privacy notice' }))
    .toHaveAttribute('href', TERMS.privacy_notice_url);
  await expect
    .element(footer.getByRole('link', { name: 'Imprint' }))
    .toHaveAttribute('href', TERMS.imprint_url);
});

test('legal document links are hidden when their URLs are unavailable', async () => {
  const screen = await render(Footer, { terms: null });
  const footer = screen.getByRole('contentinfo');

  await expect.element(footer.getByRole('link', { name: 'Terms of use' })).not.toBeInTheDocument();
  await expect
    .element(footer.getByRole('link', { name: 'Privacy notice' }))
    .not.toBeInTheDocument();
  await expect.element(footer.getByRole('link', { name: 'Imprint' })).not.toBeInTheDocument();
});
