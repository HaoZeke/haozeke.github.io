// The article contains its own BibTeX. Only opening the reader contacts OokCite.
for (const tools of document.querySelectorAll(".ook-tools")) {
  const dialog = tools.querySelector("dialog");
  if (typeof dialog?.showModal !== "function") continue;
  const open = tools.querySelector("button");
  const frame = dialog.querySelector("iframe");
  open.hidden = false;
  open.addEventListener("click", () => {
    const theme = document.body.classList.contains("dark-theme") ? "dark" : "light";
    const src = frame.dataset.src + "&theme=" + theme;
    if (frame.src !== src) frame.src = src;
    dialog.showModal();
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
