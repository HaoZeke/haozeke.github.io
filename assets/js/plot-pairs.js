// A manual theme choice can differ from the operating system preference.
// The link opens the corresponding original at full resolution.
(() => {
  const root = document.documentElement;
  const system = matchMedia("(prefers-color-scheme: dark)");
  const links = document.querySelectorAll("[data-plot-pair] a[data-light][data-dark]");
  function updatePlots() {
    const theme = root.dataset.theme;
    const dark = theme === "dark" || (theme !== "light" && system.matches);
    for (const link of links) {
      const source = link.querySelector("source");
      if (source) source.media = dark ? "screen" : "not all";
      link.href = dark ? link.dataset.dark : link.dataset.light;
    }
  }
  updatePlots();
  new MutationObserver(updatePlots).observe(root, { attributeFilter: ["data-theme"] });
  system.addEventListener("change", updatePlots);
})();
