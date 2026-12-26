// Centred displacements of three collinear, distinguishable sites.
(() => {
  const root = document.querySelector("[data-rmsd-model]");
  if (!root) return;
  const get = (selector) => root.querySelector(selector);
  const left = get("#oc-length");
  const right = get("#cn-length");
  const span = Math.sqrt(2 / 3);

  function distance(a, b) {
    return Math.sqrt(2 * (a * a + a * b + b * b)) / 3;
  }

  function fixed(value) {
    return (Math.abs(value) < 0.00005 ? 0 : value).toFixed(4) + " Å";
  }

  function project(a, b) {
    const r = distance(a - 1, b - 1);
    const p = distance(a - 2, b - 2);
    const s = (r - p + span) / Math.SQRT2;
    const d = (r + p - span) / Math.SQRT2;
    return { r, p, s, d, x: 22 + 296 * s / (span * Math.SQRT2), y: 148 - 840 * d };
  }

  const guide = Array.from({ length: 101 }, (_, i) => {
    const t = i / 50;
    const { x, y } = project(1 + Math.min(t, 1), 1 + Math.max(0, t - 1));
    return (i ? "L" : "M") + x + " " + y;
  });
  get("[data-curve]").setAttribute("d", guide.join(" "));

  function update() {
    const a = left.valueAsNumber;
    const b = right.valueAsNumber;
    const { r, p, s, d, x, y } = project(a, b);
    const ox = 170 - a * 65;
    const nx = 170 + b * 65;
    get("[data-chain]").setAttribute("x1", ox);
    get("[data-chain]").setAttribute("x2", nx);
    get("[data-o]").setAttribute("transform", "translate(" + ox + ",33)");
    get("[data-n]").setAttribute("transform", "translate(" + nx + ",33)");
    get("[data-rise]").setAttribute("x1", x);
    get("[data-rise]").setAttribute("x2", x);
    get("[data-rise]").setAttribute("y2", y);
    get("[data-point]").setAttribute("cx", x);
    get("[data-point]").setAttribute("cy", y);
    for (const [input, selector] of [[left, "[data-oc]"], [right, "[data-cn]"]]) {
      const value = input.valueAsNumber.toFixed(2);
      input.setAttribute("aria-valuetext", value + " angstroms");
      get(selector).textContent = value + " Å";
    }
    get("[data-distances]").textContent = Object.entries({ r, p, s, d })
      .map(([label, value]) => label + " = " + fixed(value)).join("    ");
    const h = (a - b) / Math.sqrt(18);
    get("[data-detour]").textContent = "Extra via this image = " + fixed(r + p - span);
    get("[data-offset]").textContent = "Signed offset h = " + fixed(h);
    get("[data-rmsd]").textContent = "RMSD to swapped structure = " + fixed(2 * Math.abs(h));
  }

  root.addEventListener("input", update);
  get("[data-swap]").addEventListener("click", () => {
    [left.value, right.value] = [right.value, left.value];
    update();
  });
  get("[data-equal]").addEventListener("click", () => {
    left.value = right.value = "1.5";
    update();
  });
  update();
  root.hidden = false;
})();
