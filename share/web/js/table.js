(function () {
    "use strict";

    const MU = window.MU;
    const {compareNames, make, sortableHead, t} = MU;

    const GLYPHS = {
        Add: "upload",
        "Add to collection": "folder-plus",
        Adjust: "sliders",
        Copy: "copy",
        Download: "download",
        Edit: "edit",
        "Edit Image": "sliders",
        "Edit Text": "text",
        "More Options": "more",
        Move: "move",
        Open: "external",
        Override: "upload",
        Permissions: "lock",
        "Pickles Override": "sliders",
        "Preview Image": "text",
        "Preview Text": "text",
        Remove: "trash",
        Rename: "edit",
        Replace: "upload",
        Restore: "restore",
        "Update path": "path"
    };

    function describe(node, name) {
        const text = t(name);
        node.dataset.glyph = GLYPHS[name];
        node.dataset.tooltip = text;
        node.title = text;
        node.setAttribute("aria-label", text);
        return node;
    }

    function action(name, handler, danger) {
        const button = describe(make("button", `link file-action${danger ? " danger" : ""}`), name);
        button.type = "button";
        button.addEventListener("click", () => handler(button));
        return button;
    }

    function downloadLink(url, name) {
        const link = describe(make("a", "link file-action"), "Download");
        link.href = url;
        link.download = name;
        return link;
    }

    function toolsCell(actions, className = "entry-actions") {
        const tools = make("div", className);
        tools.append(...actions.filter(Boolean));
        const cell = make("td", "table-options");
        cell.append(tools);
        return cell;
    }

    function nameButton(text, onOpen, className = "entry-name") {
        const button = make("button", className, text);
        button.type = "button";
        button.title = text;
        button.addEventListener("click", onOpen);
        return button;
    }

    function nameText(text, className = "entry-name") {
        const name = make("span", className, text);
        name.title = text;
        return name;
    }

    function selector(name, checked, onChange) {
        const box = make("input", "file-select");
        box.type = "checkbox";
        box.checked = checked;
        box.setAttribute("aria-label", t("Select %s", name));
        box.addEventListener("change", () => onChange(box.checked));
        return box;
    }

    function browserTable(className, columns, rows, sort) {
        const table = make("table", `data-table browser-table ${className}`);
        const head = make("thead");
        head.append(sortableHead(columns, sort && sort.column, sort && sort.descending, sort && sort.change));
        const body = make("tbody");
        body.append(...rows);
        table.append(head, body);
        const scroll = make("div", "table-scroll");
        scroll.append(table);
        return scroll;
    }

    function savedSort(view, columns, column, descending, onChange) {
        const key = `muos.${view}.sort`;
        const sort = {column, descending};
        try {
            const saved = JSON.parse(localStorage.getItem(key));
            if (columns.includes(saved.column)) {
                sort.column = saved.column;
                sort.descending = Boolean(saved.descending);
            }
        } catch (_) {
        }
        sort.change = (nextColumn, nextDescending) => {
            sort.column = nextColumn;
            sort.descending = nextDescending;
            try {
                localStorage.setItem(key, JSON.stringify({column: sort.column, descending: sort.descending}));
            } catch (_) {
            }
            onChange();
        };
        return sort;
    }

    function sorted(items, sort, naming, values = {}) {
        const value = values[sort.column];
        return [...items].sort((left, right) => {
            const result = (value && value(left) - value(right)) || compareNames(naming(left), naming(right));
            return sort.descending ? -result : result;
        });
    }

    function moreButton(left, onClick) {
        const button = make("button", "link more", t("Show more (%s left)", left));
        button.type = "button";
        button.addEventListener("click", onClick);
        return button;
    }

    Object.assign(MU, {
        action,
        actionGlyphs: GLYPHS,
        browserTable,
        downloadLink,
        moreButton,
        nameButton,
        nameText,
        savedSort,
        selector,
        sorted,
        toolsCell
    });
}());
