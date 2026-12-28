(() => {
  const diagram = document.querySelector("[data-keymap]");
  if (!diagram) return;

  // The same table supplies the drawing and the printed chapter.
  const table = document.querySelector("table.colemak-combinations, .colemak-combinations table");
  if (!table) return;
  const rows = [...table.querySelectorAll("tbody tr")].map((row) =>
    [...row.cells].map((cell) => cell.textContent.trim()),
  );
  const buttons = [...diagram.querySelectorAll("button")];
  if (rows.length !== 7 || rows.some((row) => row.length !== buttons.length + 1)) return;

  const notes = [
    "Press J on its own and XKB gives me n. Caps Lock on its own is a Backspace.",
    "Caps Lock followed by J gives me Down. The semicolon key sends Enter.",
    "Caps Lock, left Shift and J send Shift + Down. In a text editor I use this to select a line at a time.",
    "Caps Lock, left Alt and J still give me Down. H and L, however, have become Backspace and Delete.",
  ];
  const arrows = { Left: "←", Right: "→", Up: "↑", Down: "↓", Enter: "↵", Backspace: "⌫", Delete: "⌦" };
  const keys = rows.map(([position, letter], index) => {
    const key = document.createElement("div");
    key.className = "keymap-key";
    key.dataset.position = position;
    key.setAttribute("role", "img");
    for (const text of [position, "", letter]) {
      const line = document.createElement("span");
      line.textContent = text;
      key.append(line);
    }
    diagram.querySelector(index < 5 ? "[data-keys]" : "[data-brackets]").append(key);
    return key;
  });

  function show(layer) {
    buttons.forEach((button, index) => button.setAttribute("aria-pressed", String(layer === index)));
    rows.forEach((row, index) => {
      const [position, letter] = row;
      const output = row[layer + 1];
      const key = keys[index];
      const code = output.replace(/^Shift \+ /, "");
      const label = `${position}, Colemak ${letter}, sends ${output}`;
      key.title = label;
      key.setAttribute("aria-label", label);
      key.children[1].textContent = (code === output ? "" : "⇧") + (arrows[code] || code);
    });
    diagram.querySelector(".keymap-action").textContent = notes[layer];
  }

  buttons.forEach((button, index) => button.addEventListener("click", () => show(index)));
  show(1);
  diagram.hidden = false;
})();
