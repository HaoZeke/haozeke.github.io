// Keep the full code reachable by keyboard when a long example is folded.
document.addEventListener("DOMContentLoaded", () => {
  // A wide table needs a keyboard stop. A table that fits needs none.
  const tables = document.querySelectorAll(".post-content .table-scroll");
  if (tables.length && "ResizeObserver" in window) {
    const observer = new ResizeObserver(entries => {
      for (const {target} of entries) {
        const box = target.closest(".table-scroll");
        if (box.scrollWidth > box.clientWidth) box.tabIndex = 0;
        else box.removeAttribute("tabindex");
      }
    });
    for (const box of tables) {
      observer.observe(box);
      observer.observe(box.querySelector("table"));
    }
  }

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
      if (expanded) {
        block.removeAttribute("role");
        block.removeAttribute("aria-label");
      } else {
        block.setAttribute("role", "region");
        block.setAttribute("aria-label", "Code example " + (index + 1));
      }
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
