// Keep the full code reachable by keyboard when a long example is folded.
document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll(".DocSearch-Button").forEach((button) => {
    const keys = button.querySelector(".DocSearch-Button-Keys");
    const prompt = button.querySelector(".DocSearch-Button-Placeholder");
    if (keys && prompt) {
      // Let the visible button name include the platform's shortcut keys.
      const label = () => {
        if (prompt.getClientRects().length) {
          button.removeAttribute("aria-label");
        } else {
          button.setAttribute("aria-label", prompt.textContent.trim() || "Search");
        }
      };
      new ResizeObserver(label).observe(prompt);
      label();
      button.setAttribute("aria-keyshortcuts", "Control+k Meta+k");
    }
  });

  document.querySelectorAll(".highlight").forEach((block, index) => {
    if (block.scrollHeight <= 23 * parseFloat(getComputedStyle(document.documentElement).fontSize)) return;
    if (!block.id) block.id = "code-example-" + (index + 1);
    const button = document.createElement("button");
    button.type = "button";
    button.className = "code-size";
    button.setAttribute("aria-controls", block.id);
    function show(expanded) {
      block.toggleAttribute("data-folded", !expanded);
      block.tabIndex = expanded ? -1 : 0;
      button.setAttribute("aria-expanded", String(expanded));
      button.textContent = expanded ? "Collapse code" : "Expand code";
    }
    show(false);
    button.addEventListener("click", () => {
      const expand = block.hasAttribute("data-folded");
      show(expand);
      if (!expand) block.scrollIntoView({ block: "nearest" });
    });
    const parent = block.closest(".highlight-wrapper") || block;
    parent.after(button);
  });
});
