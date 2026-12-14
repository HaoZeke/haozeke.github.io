// Load the reviewed component only on demand. Inline copies use the article's own BibTeX.
let ookciteReady;
function loadOokCite() {
  if (customElements.get("ookcite-collection")) return Promise.resolve();
  return ookciteReady ??= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = "https://ookcite-api.turtletech.us/api/v1/embed/collection.js";
    script.integrity = "sha384-WHgWpkxl39sY6TDCf/s+Tyyav9yYOyYqp0/iHTXeHSYiTHRwwI6AyPtUmDaRcqIw";
    script.crossOrigin = "anonymous";
    script.referrerPolicy = "no-referrer";
    script.onload = resolve;
    script.onerror = reject;
    document.head.append(script);
  });
}

// The pinned reader replaces its entries on every search. Keep a single
// action handler and persistent link cues on its stable shadow root.
function bindReadingList(list) {
  const root = list.shadowRoot;
  const styles = new CSSStyleSheet();
  styles.replaceSync(`
    .cite a, .foot a { text-decoration: underline; text-underline-offset: .15em; }
    .chip { min-height: 28px; box-sizing: border-box; overflow-wrap: anywhere; }
    .search { min-width: 0; }
    .drawer pre { white-space: pre-wrap; overflow-wrap: anywhere; }
  `);
  root.adoptedStyleSheets = [...root.adoptedStyleSheets, styles];
  root.addEventListener("click", async event => {
    const button = event.target.closest("button[data-toggle], button[data-copy-bib]");
    if (!button) return;
    const id = button.dataset.toggle || button.dataset.copyBib;
    const drawer = root.getElementById(id);
    if (!drawer) return;
    event.stopPropagation();
    if (button.dataset.toggle) {
      button.setAttribute("aria-expanded", String(drawer.classList.toggle("open")));
      return;
    }
    try {
      await navigator.clipboard.writeText(drawer.textContent);
      button.textContent = "Copied";
      setTimeout(() => { button.textContent = "Copy BibTeX"; }, 1800);
    } catch {
      drawer.classList.add("open");
      button.parentElement.querySelector('[data-toggle="' + id + '"]').setAttribute("aria-expanded", "true");
      window.getSelection().selectAllChildren(drawer);
    }
  }, true);
}

for (const tools of document.querySelectorAll(".ook-tools")) {
  const dialog = tools.querySelector("dialog");
  if (typeof dialog?.showModal !== "function") continue;
  const open = tools.querySelector("button");
  const reader = dialog.querySelector(".ook-reader");
  open.hidden = false;
  dialog.addEventListener("keydown", event => {
    if (event.key === "Escape") {
      event.preventDefault();
      dialog.close();
    }
  });
  open.addEventListener("click", async () => {
    dialog.showModal();
    try {
      await loadOokCite();
      const theme = document.body.classList.contains("dark-theme") ? "dark" : "light";
      let list = reader.querySelector("ookcite-collection");
      if (list) {
        list.setAttribute("theme", theme);
        return;
      }
      list = document.createElement("ookcite-collection");
      list.setAttribute("theme", theme);
      list.setAttribute("group-by", "none");
      list.setAttribute("hide-header", "true");
      list.setAttribute("compact", "true");
      bindReadingList(list);
      reader.replaceChildren(list);
      list.setAttribute("token", reader.dataset.token);
    } catch {
      ookciteReady = undefined;
      reader.textContent = "The embedded list is unavailable. Use the link above to open it in OokCite.";
    }
  });
}

for (const row of document.querySelectorAll(".ook-copy")) {
  const button = row.querySelector("button");
  const field = row.querySelector("textarea");
  const status = row.querySelector('[role="status"]');
  button.hidden = false;
  let timer;
  button.addEventListener("click", async () => {
    clearTimeout(timer);
    try {
      await navigator.clipboard.writeText(field.value);
      status.textContent = "Copied";
    } catch {
      row.querySelector("details").open = true;
      field.focus();
      field.select();
      status.textContent = "Selected for manual copying";
    }
    timer = setTimeout(() => { status.textContent = ""; }, 3000);
  });
}
