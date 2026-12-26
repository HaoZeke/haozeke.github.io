// The endpoints are shared. Keep the two fits fixed as the reader changes bands.
(() => {
  const root = document.querySelector("[data-band-images]");
  if (!root) return;
  const rows = JSON.parse(root.dataset.bandImages);
  const image = root.querySelector("input");
  const [raw, rotated] = root.querySelectorAll("svg");
  const L = +rows.find(row => row.step === "28" && row.image === "0").p;
  let points;
  let step = "28";
  const number = value => (Math.abs(value) < 0.000005 ? 0 : value).toFixed(5);
  const length = value => number(value) + " \u00c5";
  const label = (key, value) => {
    root.querySelector("[data-" + key + "]").textContent = value;
  };
  const rawPoint = ({r, p}) => [32 + 162 * r / L, 188 - 162 * p / L];
  const plotPoint = ({s, d}) => [38 + 171 * s / (Math.SQRT2 * L), 188 - 3300 * d];
  function curve(panel, transform) {
    const dots = panel.querySelector("[data-dots]");
    dots.replaceChildren();
    const xy = points.map(transform);
    panel.querySelector("[data-path]").setAttribute("d", "M" + xy.join("L"));
    for (const [x, y] of xy) {
      const dot = document.createElementNS("http://www.w3.org/2000/svg", "circle");
      dot.setAttribute("cx", x);
      dot.setAttribute("cy", y);
      dot.setAttribute("r", 2.45);
      dots.append(dot);
    }
  }
  function perpendicular(panel, [x, y], [a, b]) {
    const dot = panel.querySelector("[data-point]");
    dot.setAttribute("cx", x);
    dot.setAttribute("cy", y);
    const progress = panel.querySelector("[data-progress]");
    progress.setAttribute("x2", a);
    progress.setAttribute("y2", b);
    const line = panel.querySelector("[data-perp]");
    for (const [key, value] of Object.entries({ x1: a, y1: b, x2: x, y2: y })) {
      line.setAttribute(key, value);
    }
  }
  function update() {
    const point = points[+image.value];
    const {r, p, s, d, energy} = point;
    const h = (r + p - L) / 2;
    const [x, y] = rawPoint(point);
    raw.querySelector("[data-guide]").setAttribute("d", "M32 " + y + "H" + x + "V188");
    perpendicular(raw, [x, y], rawPoint({r: r - h, p: p - h}));
    perpendicular(rotated, plotPoint(point), plotPoint({s, d: 0}));
    label("image-number", image.value + " / 19");
    label("r", "r = " + length(r));
    label("p", "p = " + length(p));
    label("sum", "r + p \u2212 L = " + length(2 * h));
    const fraction = (100 * s / (Math.SQRT2 * L)).toFixed(1);
    label("s", "Progress, s = " + length(s) + " (" + fraction + "% of RP)");
    label("d", "Deviation, d = " + length(d));
    label("selection", "Step " + step + ", image " + image.value);
    label("energy", "E = " + number(energy) + " eV");
  }
  function selectBand(which) {
    step = which;
    for (const button of root.querySelectorAll("[data-step]")) {
      button.setAttribute("aria-pressed", String(button.dataset.step === step));
    }
    points = rows.filter(row => row.step === step).sort((a, b) => a.image - b.image).map(row => {
      const r = +row.r;
      const p = +row.p;
      return {r, p, s: (r - p + L) / Math.SQRT2, d: (r + p - L) / Math.SQRT2, energy: +row.energy};
    });
    curve(raw, rawPoint);
    curve(rotated, plotPoint);
    update();
  }
  for (const button of root.querySelectorAll("[data-step]")) {
    button.addEventListener("click", () => selectBand(button.dataset.step));
  }
  for (const button of root.querySelectorAll("[data-maximum]")) {
    button.addEventListener("click", () => {
      const values = points.map(point => point[button.dataset.maximum]);
      image.value = values.indexOf(Math.max(...values));
      update();
    });
  }
  image.addEventListener("input", update);
  selectBand(step);
  root.hidden = false;
})();
