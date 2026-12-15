<script lang="ts">
  import { resolve } from '$app/paths';

  let { status, message }: { status: number; message: string } = $props();
</script>

<svelte:head>
  <title>{status === 404 ? 'Not found' : 'Error'} · Status List Portal</title>
</svelte:head>

{#if status === 404}
  <h1>This page does not exist</h1>
  <p class="lead">{message || 'Check the address, or go back to your issuers.'}</p>
{:else}
  <h1>Something went wrong</h1>
  <p class="lead">{message || 'Please try again in a moment.'}</p>
{/if}
<p><a href={resolve('/')}>Go to the home page</a></p>
