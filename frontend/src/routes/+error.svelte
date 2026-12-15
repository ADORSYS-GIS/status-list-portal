<script lang="ts">
  import { page } from '$app/state';
  import { legalDocuments } from '#lib/legal-documents.ts';
  import Footer from '#lib/components/Footer.svelte';
  import ErrorView from '#lib/components/ErrorView.svelte';
  import '#lib/css/global.css';
</script>

{#if page.status === 401}
  <h1>Please sign in again</h1>
  <p class="lead">{page.error?.message}</p>
  <p>
    <!-- The backend serves this URL: it starts the sign-in, so the browser leaves the app. -->
    <!-- eslint-disable-next-line svelte/no-navigation-without-resolve -->
    <a class="button primary" href="/api/v1/session/github" data-sveltekit-reload>
      Sign in with GitHub
    </a>
  </p>
{:else}
  <ErrorView status={page.status} message={page.error?.message ?? ''} />
{/if}
<Footer legal={legalDocuments()} />
