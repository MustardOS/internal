(function () {
    "use strict";

    const KEY = "muos.scheme";
    const root = document.documentElement;

    try {
        const saved = localStorage.getItem(KEY);
        if (saved === "light" || saved === "dark") root.dataset.scheme = saved;
    } catch (_) {
    }

    function paint() {
        document.querySelector('meta[name="theme-color"]').content = getComputedStyle(root).getPropertyValue("--bg").trim();
    }

    document.addEventListener("DOMContentLoaded", () => {
        for (const button of document.querySelectorAll(".scheme-button")) {
            button.addEventListener("click", () => {
                root.dataset.scheme = root.dataset.scheme === "light" ? "dark" : "light";
                try {
                    localStorage.setItem(KEY, root.dataset.scheme);
                } catch (_) {
                }
                paint();
            });
        }
        paint();
    });
}());
