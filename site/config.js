// Every URL, version and constant the page uses. The HTML carries the same fallback links so it works without JavaScript.
// The JSON-LD block and assets/og-card.png carry no version on purpose; the version shown on the page comes from GitHub,
// with fallbackVersion below as the value the HTML ships with. Update both at release.
window.ULTRA = Object.freeze({
  name: "Ultra Transcribe",
  site: "https://ultra.achraf.tn/",
  author: { name: "achraf.tn", url: "https://achraf.tn" },
  repo: "Ashref-dev/ultra-meet-v2",
  repoUrl: "https://github.com/Ashref-dev/ultra-meet-v2",
  releasesUrl: "https://github.com/Ashref-dev/ultra-meet-v2/releases",
  // Releases are marked pre-release, so /releases/latest answers 404. The list endpoint includes them.
  releasesApi: "https://api.github.com/repos/Ashref-dev/ultra-meet-v2/releases?per_page=1",
  assetPattern: /^Ultra-Transcribe-.+\.zip$/i,
  fallbackVersion: "0.7.2",
  requirements: "Apple Silicon · macOS 15 or later",
  releaseCacheKey: "ultra-release-v1",
  releaseCacheMinutes: 30,
});
