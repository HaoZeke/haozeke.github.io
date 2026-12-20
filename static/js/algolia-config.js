// Quick search is also available if the local index cannot be downloaded.
(() => {
  let client;
  function connect({app, key, name}) {
    if (!app || !key || !name) return Promise.reject(new Error("Search is not configured"));
    if (!client) {
      client = new Promise((resolve, reject) => {
        const script = document.createElement("script");
        script.src = "https://cdn.jsdelivr.net/npm/algoliasearch@4/dist/algoliasearch-lite.umd.js";
        script.onload = resolve;
        script.onerror = reject;
        document.head.append(script);
      }).then(() => window.algoliasearch(app, key).initIndex(name)).catch(error => {
        client = null;
        throw error;
      });
    }
    return client;
  }

  window.searchFallback = async (options, query, sections) => {
    const service = await connect(options);
    const {hits} = await service.search(query, {
      hitsPerPage: 50,
      attributesToRetrieve: ["url", "url_without_anchor", "hierarchy", "content"]
    });
    const pages = new Map();
    for (const hit of hits) {
      const url = new URL(hit.url_without_anchor || hit.url, location.origin);
      const section = url.pathname.split("/")[1];
      if (url.origin !== location.origin || !sections.includes(section) || pages.has(url.pathname)) continue;
      const headings = hit.hierarchy || {};
      pages.set(url.pathname, {
        row: {link: url.href, section, title: headings.lvl1 || headings.lvl0 || url.pathname},
        snippet: (hit.content || "").slice(0, 205)
      });
    }
    return Array.from(pages.values());
  };
})();
