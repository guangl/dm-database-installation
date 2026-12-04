const article = document.querySelector("article");
const headings = [...article.querySelectorAll("h2[id]")];
const contents = document.querySelector(".contents");
const toc = document.querySelector("#toc");

if (headings.length) {
  const links = headings.map(heading => {
    const link = document.createElement("a");
    link.textContent = heading.textContent;
    link.href = "#" + encodeURIComponent(heading.id);
    toc.append(link);
    return link;
  });
  contents.hidden = false;
  const details = contents.querySelector("details");
  const small = matchMedia("(max-width: 800px)");
  const adjustMenu = () => { details.open = !small.matches; };
  adjustMenu();
  small.addEventListener("change", adjustMenu);
  toc.addEventListener("click", () => { if (small.matches) details.open = false; });
  function markSection() {
    let current = 0;
    headings.forEach((heading, i) => {
      if (heading.getBoundingClientRect().top < 100) current = i;
    });
    links.forEach((link, i) => {
      if (i === current) link.setAttribute("aria-current", "location");
      else link.removeAttribute("aria-current");
    });
  }
  markSection();
  addEventListener("scroll", markSection, { passive: true });
}

for (const table of article.querySelectorAll("table")) {
  const wrapper = document.createElement("div");
  wrapper.className = "table-wrap";
  wrapper.tabIndex = 0;
  wrapper.setAttribute("role", "region");
  wrapper.setAttribute("aria-label", table.querySelector("th")?.textContent + "表");
  table.before(wrapper);
  wrapper.append(table);
}
for (const pre of article.querySelectorAll("pre")) {
  const outer = pre.closest(".highlighter-rouge") || pre;
  const shell = outer.classList.contains("language-bash");
  const wrapper = document.createElement("div");
  wrapper.className = "snippet";
  const bar = document.createElement("div");
  bar.className = "snippet-bar";
  const label = document.createElement("span");
  label.textContent = shell ? "Shell" : "终端输出";
  bar.append(label);
  if (navigator.clipboard) {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = "复制";
    button.setAttribute("aria-live", "polite");
    let reset;
    button.addEventListener("click", async () => {
      clearTimeout(reset);
      try {
        await navigator.clipboard.writeText(pre.textContent.trimEnd());
        button.textContent = "已复制";
      } catch {
        button.textContent = "请手动复制";
      }
      reset = setTimeout(() => { button.textContent = "复制"; }, 1800);
    });
    bar.append(button);
  }
  outer.before(wrapper);
  wrapper.append(bar, outer);
}
