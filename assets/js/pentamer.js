// Both fits use the saved coordinates. The checkbox changes only the match.
(() => {
  const root = document.querySelector("[data-pentamer]");
  if (!root) return;
  const frames = JSON.parse(root.dataset.frames);
  const get = (name) => root.querySelector("[data-" + name + "]");
  const slider = root.querySelector("#exchange-image");
  const free = root.querySelector("#exchange-free");
  const axis = frames.at(-1).fixed[0];
  const point = ([r, p]) => [196 + 130 * r / axis, 181 - 130 * p / axis];
  const atoms = root.querySelectorAll("[data-atom]");
  const sites = frames.map(() => {
    const c = document.createElementNS("http://www.w3.org/2000/svg", "circle");
    c.setAttribute("r", "2.4");
    c.setAttribute("fill", "currentColor");
    get("sites").append(c);
    return c;
  });
  const place = (c, [x, y]) => {
    c.setAttribute("cx", x);
    c.setAttribute("cy", y);
  };
  const fmt = (x) => (Math.abs(x) < 0.000005 ? 0 : x).toFixed(5);
  function draw() {
    const i = slider.valueAsNumber;
    const frame = frames[i];
    const match = free.checked ? "free" : "fixed";
    const [r, p] = frame[match];
    const points = frames.map((f) => point(f[match]));
    atoms.forEach((atom, id) => {
      const [y, z] = frame.yz[id];
      atom.setAttribute("transform", "translate(" + (80 + 64 * y) + " " + (109 - 64 * z) + ")");
    });
    points.forEach((xy, j) => place(sites[j], xy));
    get("path").setAttribute("points", points.map((xy) => xy.join(",")).join(" "));
    place(get("current"), points[i]);
    get("baseline").setAttribute("visibility", free.checked ? "hidden" : "visible");
    get("end").textContent = free.checked ? "" : "P";
    get("start").textContent = free.checked ? "R, P" : "R";
    get("start").setAttribute("y", free.checked ? 163 : 45);
    get("start").setAttribute("x", free.checked ? 240 : 213);
    get("image").textContent = i + " / 8";
    const role = i === 0 ? "reactant" : i === 8 ? "product" : i === 4 ? "climbing image" : "intermediate";
    slider.setAttribute("aria-valuetext", "Image " + i + " of 0 to 8, " + role);
    get("rp").textContent = "r = " + fmt(r) + " Å, p = " + fmt(p) + " Å";
    get("coords").textContent = free.checked
      ? "R and P coincide. No axis for s or d."
      : "s = " + fmt((r - p + axis) / Math.SQRT2) + " Å, d = " + fmt((r + p - axis) / Math.SQRT2) + " Å";
    get("energy").textContent = "File " + fmt(frame.stored) + " eV, direct " + fmt(frame.direct) + " eV";
    get("gap").textContent = "Direct minus file " + fmt(frame.direct - frame.stored) + " eV";
  }
  slider.addEventListener("input", draw);
  free.addEventListener("change", draw);
  draw();
  root.hidden = false;
})();
