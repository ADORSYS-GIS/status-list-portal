import { createApi, errorMessage } from '#lib/api/index.ts';
import { legalDocuments } from '#lib/legal-documents.ts';

import type { LayoutLoad } from './$types';

// The backend serves one page for every path; the app renders in the browser.
export const ssr = false;

export const load: LayoutLoad = async ({ fetch }) => {
  const api = createApi(fetch);
  const [me, terms] = await Promise.all([api.GET('/api/v1/me'), api.GET('/api/v1/terms')]);
  const appError =
    me.error && me.response.status !== 401
      ? { status: me.response.status, message: errorMessage(me.error) }
      : null;
  return { user: me.data ?? null, terms: terms.data ?? null, legal: legalDocuments(), appError };
};
