/* ============================================================
   Anton downloads site — behavior
   ------------------------------------------------------------
   HOW DOWNLOADS ARE WIRED
   Every link and version on this page comes from releases.json, which is a
   verbatim copy of the release manifest the in-app updater reads. It is
   refreshed by packaging/release.sh at publish time.

   Nothing here is hardcoded, and that is the point. Platforms are released
   independently — an Android-only release leaves macOS on whatever it was
   genuinely last built at — so a single hardcoded "current version" would be
   wrong for every platform that release did not rebuild. Reading the manifest
   means the page says exactly what was published, per platform, and cannot
   drift from what the updater offers.

   Served from our own origin rather than fetched from GitHub because GitHub
   sends no Access-Control-Allow-Origin on release assets: the download 302s to
   release-assets.githubusercontent.com, which sets no CORS headers, so a
   browser fetch straight to the release is blocked.

   A platform absent from the manifest renders as "Coming soon" rather than a
   link that 404s.
   ============================================================ */

/* data-dl / data-ver attribute -> the platform key in the manifest. The
   attribute names are the page's vocabulary, the keys are the manifest's; this
   is the one place the two meet. */
const PLATFORM_OF = {
  "android":      "android-arm64", // nearly every phone; see artifactFor
  "android-armv7":  "android-armv7",
  "android-x86_64": "android-x86_64",
  "ios":          "ios",
  "macos-arm64":  "macos-arm64",
  "macos-x86_64": "macos-intel",
  "linux-amd64":  "linux-x86",
  "linux-arm64":  "linux-arm64",
  "linux-desktop-amd64": "linux-desktop-x86",
  // Legacy grouped labels, kept so older markup keeps working. "server" maps to
  // Linux because that is the only server artifact this page links directly.
  "mobile":       "android-arm64",
  "server":       "linux-x86",
  "macos":        "macos-arm64",
  "linux":        "linux-x86",
};

/* ---- release data ---- */
async function loadReleases() {
  try {
    const res = await fetch("./releases.json", { cache: "no-cache" });
    if (!res.ok) return {};
    const manifest = await res.json();
    return manifest && typeof manifest.artifacts === "object" ? manifest.artifacts : {};
  } catch {
    // A missing or unparseable releases.json leaves every button as "Coming
    // soon". Degrading to that is right: a dead link that looks live is worse
    // than an honest placeholder.
    return {};
  }
}

/* The release entry for a data-dl / data-ver name. Until a release has one APK
   per CPU type, the main Android button gives the single one for all of them. */
function artifactFor(artifacts, name) {
  const key = PLATFORM_OF[name];
  return artifacts[key] || (key === "android-arm64" ? artifacts.android : undefined);
}

/* Smaller links to files few people need: shown, with the size, only once the
   file is published. */
function showOptional(artifacts) {
  document.querySelectorAll("[data-optional]").forEach((el) => {
    const art = artifactFor(artifacts, el.getAttribute("data-optional"));
    if (!art || !art.url) return;
    el.querySelector(".dl-size").textContent = formatSize(art.size);
    el.hidden = false;
    el.parentElement.hidden = false;
  });
}

function wireDownloads(artifacts) {
  document.querySelectorAll("[data-dl]").forEach((el) => {
    const art = artifactFor(artifacts, el.getAttribute("data-dl"));
    const url = art && art.url;

    el.setAttribute("href", url || "#");
    if (!url) {
      el.setAttribute("title", "Download link coming soon");
      el.addEventListener("click", (e) => {
        e.preventDefault();
        flash(el, "Coming soon");
      });
      return;
    }
    el.setAttribute("rel", "noopener");
    if (art.version) el.setAttribute("title", `${art.version} · ${formatSize(art.size)}`);
  });
}

function fillVersions(artifacts) {
  document.querySelectorAll("[data-ver]").forEach((el) => {
    const art = artifactFor(artifacts, el.getAttribute("data-ver"));
    el.textContent = (art && art.version) || "";
  });
  document.querySelectorAll("[data-size]").forEach((el) => {
    const art = artifactFor(artifacts, el.getAttribute("data-size"));
    el.textContent = art ? formatSize(art.size) : "";
  });
}

function formatSize(bytes) {
  if (!bytes) return "";
  const mb = bytes / (1024 * 1024);
  return mb >= 1 ? `${mb.toFixed(1)} MB` : `${Math.round(bytes / 1024)} KB`;
}

loadReleases().then((artifacts) => {
  wireDownloads(artifacts);
  fillVersions(artifacts);
  showOptional(artifacts);
});

/* ---- OS detection: highlight the visitor's platform ---- */
(function detectOS() {
  const ua = navigator.userAgent || "";
  const p = navigator.platform || "";
  // Big-screen Android browsers ask for the desktop site and then say they are
  // Linux; iPads say they are Macs. A finger as the main pointer gives the first
  // away (a touchscreen laptop's is still its trackpad), and more than one touch
  // point the second, as no Mac has a touchscreen.
  const finger = matchMedia("(pointer: coarse)").matches;
  let os = null;
  if (/Android/i.test(ua) || (/Linux/i.test(p) && finger)) os = "android";
  else if (/iPhone|iPad|iPod/i.test(ua) || (/Mac/i.test(p) && navigator.maxTouchPoints > 1)) os = "ios";
  else if (/Mac/i.test(p) || /Mac OS X/i.test(ua)) os = "macos";
  else if (/Linux/i.test(p)) os = "linux";
  else if (/Win/i.test(p)) os = null; // no Windows server build

  // hero button label
  const label = document.querySelector(".os-label");
  const names = { android: "Android", ios: "iOS", macos: "macOS", linux: "Linux" };
  if (label && os) label.textContent = "Download for " + names[os];

  // badge the matching card
  if (os) {
    const card = document.querySelector(`.card[data-platform="${os}"]`);
    if (card) {
      card.classList.add("is-your-os");
      const h4 = card.querySelector("h4");
      if (h4 && !h4.querySelector(".your-os-badge")) {
        const badge = document.createElement("span");
        badge.className = "your-os-badge";
        badge.textContent = "your OS";
        h4.appendChild(badge);
      }
    }
  }
})();

/* ---- copy buttons on code blocks ---- */
document.querySelectorAll("[data-copy]").forEach((btn) => {
  btn.addEventListener("click", async () => {
    const code = btn.parentElement.querySelector("code");
    const text = code ? code.innerText : "";
    try {
      await navigator.clipboard.writeText(text);
      const prev = btn.textContent;
      btn.textContent = "Copied ✓";
      btn.classList.add("copied");
      setTimeout(() => { btn.textContent = prev; btn.classList.remove("copied"); }, 1400);
    } catch {
      flash(btn, "Press ⌘/Ctrl+C");
    }
  });
});

/* ---- small helper: transient label swap ---- */
function flash(el, msg) {
  const prev = el.textContent;
  el.textContent = msg;
  setTimeout(() => { el.textContent = prev; }, 1300);
}

/* ---- footer year ---- */
const yearEl = document.getElementById("year");
if (yearEl) yearEl.textContent = new Date().getFullYear();

/* ---- links into a collapsed panel ----
   The DMG fallback lives in a <details> (#manual-install); a link to it, or to
   anything inside one, should land on it open rather than on a closed summary. */
function openLinkedDetails() {
  const id = decodeURIComponent(location.hash.slice(1));
  const target = id && document.getElementById(id);
  const details = target && target.closest("details");
  if (!details || details.open) return;
  details.open = true;
  target.scrollIntoView();
}
openLinkedDetails();
window.addEventListener("hashchange", openLinkedDetails);

/* ---- hero: the app grows from a phone to a laptop as the beach gets dark ---- */
function growHero() {
  const hero = document.querySelector(".home .hero");
  if (!hero || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const nav = document.querySelector(".nav");
  const pin = hero.querySelector(".hero-pin");
  const copy = hero.querySelector(".hero-copy");
  const device = hero.querySelector(".device");
  const screen = hero.querySelector(".device-screen");
  const base = hero.querySelector(".device-base");
  const shots = [...screen.children];
  const widths = shots.map((img) => Number(img.getAttribute("width"))); // the app's own width, not the drawn one
  // The device is placed against the pinned scene, not the text column.
  pin.append(device);
  hero.classList.add("is-live");

  const clamp = (x) => Math.min(1, Math.max(0, x));
  const mix = (a, b, t) => a + (b - a) * t;
  const span = (p, from, to) => { const t = clamp((p - from) / (to - from)); return t * t * (3 - 2 * t); };
  let stops;

  function measure() {
    const inner = copy.parentElement;
    const W = pin.clientWidth, H = pin.clientHeight, narrow = W <= 900;
    const fit = (w, h, maxW, maxH) => { const k = Math.min(maxW / w, maxH / h); return { w: w * k, h: h * k }; };
    const phone = fit(390, 844, W * .62, Math.min(H - 84, 664));
    const column = inner.clientWidth;
    stops = [
      { ...phone, r: 34, b: 9, app: 390,
        x: narrow ? W / 2 : W / 2 + Math.min(column, 1120) * .3,
        y: narrow ? inner.offsetTop + copy.offsetTop + copy.offsetHeight + 16 + phone.h / 2 : H / 2 },
      { ...fit(834, 1112, W * .82, H - 92), r: 26, b: 14, app: 834, x: W / 2, y: H / 2 },
      { ...fit(1440, 900, W * .87, H - 104), r: 14, b: 10, app: 1440, x: W / 2, y: H / 2 - 7 },
    ];
    draw();
  }

  function draw() {
    const top = hero.getBoundingClientRect().top - 64;
    const p = clamp(-top / (hero.offsetHeight - pin.offsetHeight));
    const toTablet = span(p, .06, .4), toLaptop = span(p, .52, .86);
    const [from, to, t] = toLaptop > 0 ? [stops[1], stops[2], toLaptop] : [stops[0], stops[1], toTablet];
    const at = (key) => mix(from[key], to[key], t);

    const small = Math.min(1, pin.clientWidth / 900 + .3); // thinner frames on a phone
    const frame = at("b") * small, w = at("w") + frame * 2, h = at("h") + frame * 2;
    device.style.width = `${w}px`;
    device.style.height = `${h}px`;
    device.style.transform = `translate(${at("x") - w / 2}px, ${at("y") - h / 2}px)`;
    screen.style.borderWidth = `${frame}px`;
    screen.style.borderRadius = `${at("r") * small}px`;
    base.style.opacity = span(toLaptop, .6, 1);

    // The shot taken nearest this width, fading into the next one over it.
    const app = at("app");
    shots.forEach((img, i) => {
      const grown = widths[i] - widths[i - 1];
      if (i === 0) img.style.opacity = 1;
      // The same width twice is the app's dark theme, then its light one: they
      // change over, top to bottom, while the iPad holds still and night falls.
      else if (grown === 0) {
        const shown = span(p, .4, .52);
        img.style.opacity = shown > 0 ? 1 : 0;
        img.style.clipPath = `inset(0 0 ${100 - 100 * shown}% 0)`;
      }
      else img.style.opacity = span((app - widths[i - 1]) / grown, .4, .6);
    });

    const away = span(p, .02, .16);
    copy.style.opacity = 1 - away;
    copy.style.transform = `translateY(${-40 * away}px)`;
    copy.style.visibility = away === 1 ? "hidden" : "";
    hero.style.setProperty("--dusk", span(p, .08, .5));
    hero.style.setProperty("--night", span(p, .48, .95));
    nav.classList.toggle("on-day", p < .22);
  }

  let queued = false;
  addEventListener("scroll", () => {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; draw(); });
  }, { passive: true });
  addEventListener("resize", measure);
  measure();
}

growHero();
