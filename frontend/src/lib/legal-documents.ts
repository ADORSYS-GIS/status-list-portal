export interface LegalDocuments {
  terms: string;
  privacyNotice: string;
  imprint: string;
}

/** URLs placed in the app shell by the server after validating its configuration. */
export function legalDocuments(): LegalDocuments {
  function url(name: string): string {
    const value = document.querySelector<HTMLMetaElement>(`meta[name="${name}"]`)?.content;
    if (!value) throw new Error(`The server did not provide the ${name} URL.`);
    return value;
  }

  return {
    terms: url('terms-url'),
    privacyNotice: url('privacy-notice-url'),
    imprint: url('imprint-url'),
  };
}
