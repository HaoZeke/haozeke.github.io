// Keep the full code reachable by keyboard when a long example is folded.
document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll(".DocSearch-Button").forEach((button, index) => {
    const keys = button.querySelector(".DocSearch-Button-Keys");
    const prompt = button.querySelector(".DocSearch-Button-Placeholder");
    if (keys && prompt) {
      if (!prompt.id) prompt.id = "search-text-" + index;
      if (!keys.id) keys.id = "search-keys-" + index;
      button.setAttribute("aria-labelledby", prompt.id + " " + keys.id);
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
