(function () {
    "use strict";

    const MU = window.MU;
    const {api, ask, busy, el, showToast, t} = MU;
    const REPORT_LIMIT = 120000;
    const REPORT_POLL = 1500;
    const report = el("device-report");

    const start = (action) => api(`api/device/${action}`, {method: "POST"});
    const wait = (time) => new Promise((resolve) => setTimeout(resolve, time));

    async function power(action, question, done) {
        if (!await MU.ensureUnlocked() || !await ask(question)) return;
        try {
            await start(action);
            showToast(done, "good");
        } catch (error) {
            showToast(error.message, "bad");
        }
    }

    async function readReport() {
        const response = await fetch(`state/report.json?_=${Date.now()}`, {cache: "no-store"});
        return response.ok ? response.json() : {};
    }

    async function newReport() {
        const {started} = await readReport();
        await start("report");

        const deadline = Date.now() + REPORT_LIMIT;
        while (Date.now() < deadline) {
            await wait(REPORT_POLL);
            const progress = await readReport();
            if (progress.started === started) continue;
            if (progress.state === "ready") return progress;
            if (progress.state === "failed") break;
        }
        throw new Error(t("The report could not be saved"));
    }

    async function makeReport() {
        if (!await MU.ensureUnlocked()) return;
        try {
            await busy(report, t("Collecting..."), async () => {
                const {root, file} = await newReport();
                MU.startDownload(`api/files/${root}/download/${encodeURIComponent(file)}`, file);
            });
        } catch (error) {
            showToast(error.message, "bad");
        }
    }

    MU.onAuthChange(() => {
        [report, el("device-restart"), el("device-shutdown")].forEach((button) => { button.hidden = MU.readOnly(); });
    });
    report.addEventListener("click", makeReport);
    el("device-restart").addEventListener("click", () => power("restart", {
        title: t("Reboot the device?"),
        message: t("Anything running is closed first. This page picks up again once the device is back."),
        confirm: t("Reboot")
    }, t("Rebooting...")));
    el("device-shutdown").addEventListener("click", () => power("shutdown", {
        title: t("Shut down the device?"),
        message: t("Anything running is closed first. Use the power button on the device to turn it back on."),
        confirm: t("Shut Down"),
        danger: true
    }, t("Shutting down...")));
}());
