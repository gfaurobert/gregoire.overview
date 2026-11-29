.pragma library

// Adapter helpers for the overview app panel. QML owns the processes and
// timers; this file picks a source and turns launcher replies into rows.

var FAIL_LIMIT = 3;

function configuredSource(raw) {
    var value = String(raw || "auto");
    if (value === "auto" || value === "omacast" || value === "omarchycast" || value === "omarchy")
        return value;
    return "auto";
}

function omacastAvailable(detect) {
    return !!(detect && (detect.omacastPing || detect.omacastEnabled));
}

function omarchycastAvailable(detect) {
    return !!(detect && detect.omarchycastSocket);
}

// "" means detection has not finished yet (auto should wait).
function pickSource(configured, detect) {
    var source = configuredSource(configured);
    var ready = !!(detect && detect.complete);
    if (source === "omarchy")
        return "omarchy";
    if (source === "omacast")
        return (!ready || omacastAvailable(detect)) ? "omacast" : "omarchy";
    if (source === "omarchycast")
        return omarchycastAvailable(detect) ? "omarchycast" : "omarchy";
    if (!ready)
        return "";
    if (omacastAvailable(detect))
        return "omacast";
    if (omarchycastAvailable(detect))
        return "omarchycast";
    return "omarchy";
}

function usingLabel(configured, effective, detect, healthy) {
    var source = configuredSource(configured);
    var chosen = effective || "omarchy";
    if (chosen === "omacast")
        return healthy === false ? "desktop entries (omacast unavailable)" : "omacast";
    if (chosen === "omarchycast")
        return healthy === false ? "desktop entries (omarchycast unavailable)" : "omarchycast";
    if (source === "omacast")
        return "desktop entries (omacast unavailable)";
    if (source === "omarchycast")
        return "desktop entries (omarchycast not running)";
    if (source === "auto" && !detect)
        return "desktop entries";
    return "desktop entries";
}

function parseDetect(text) {
    try {
        var doc = JSON.parse(String(text || ""));
        if (!doc || typeof doc !== "object")
            return null;
        return {
            complete: true,
            listPlugins: doc.listPlugins === true,
            omacastEnabled: doc.omacastEnabled === true,
            omacastInstalled: doc.omacastInstalled === true,
            omacastPing: doc.omacastPing === true,
            omarchycastEnabled: doc.omarchycastEnabled === true,
            omarchycastInstalled: doc.omarchycastInstalled === true,
            omarchycastSocket: doc.omarchycastSocket === true
        };
    } catch (error) {
        return null;
    }
}

function finalizeRows(rows) {
    var apps = rows.filter(function (row) { return row.kind === "app"; }).slice(0, 5);
    var commands = rows.filter(function (row) { return row.kind !== "app"; });
    return apps.concat(commands).slice(0, 8);
}

function parseOmacast(text, plainLine) {
    var reply;
    try {
        reply = JSON.parse(String(text || "").slice(0, 2000000));
    } catch (error) {
        return { ok: false };
    }
    if (!reply || reply.ok !== true || !Array.isArray(reply.data))
        return { ok: false };
    var rows = [];
    for (var s = 0; s < reply.data.length && s < 20; s++) {
        var section = reply.data[s];
        if (!section || !Array.isArray(section.rows) || section.id === "fallback-commands")
            continue;
        for (var r = 0; r < section.rows.length && r < 60; r++) {
            var row = section.rows[r];
            if (!row || row.disabled === true)
                continue;
            var kind = String(row.kind || "");
            if (kind !== "app" && kind !== "omarchy-action")
                continue;
            var id = plainLine(row.id, 200);
            if (!/^(app|omarchy):[A-Za-z0-9._@+-]+$/.test(id))
                continue;
            var appId = kind === "app" ? plainLine(row.appId || row.bundleId || id.slice(4), 200) : "";
            rows.push({
                source: "omacast",
                kind: kind,
                id: id,
                desktopId: appId,
                title: plainLine(row.title),
                subtitle: plainLine(row.subtitle),
                typeLabel: plainLine(row.typeLabel || (kind === "app" ? "Application" : "Command"), 40),
                glyph: plainLine(row.glyph, 8),
                glyphFont: String(row.glyphFont || "") === "omarchy" ? "omarchy" : "",
                iconName: plainLine(row.iconName, 200)
            });
            if (rows.length >= 40)
                break;
        }
        if (rows.length >= 40)
            break;
    }
    return { ok: true, rows: finalizeRows(rows) };
}

function parseOmarchycast(text, plainLine) {
    var reply;
    try {
        reply = JSON.parse(String(text || "").slice(0, 2000000));
    } catch (error) {
        return { ok: false };
    }
    if (!reply || reply.ok !== true || !Array.isArray(reply.items))
        return { ok: false };
    var rows = [];
    for (var i = 0; i < reply.items.length && i < 60; i++) {
        var item = reply.items[i];
        if (!item)
            continue;
        var kindLabel = String(item.kind || "");
        var kind = "";
        if (kindLabel === "Application" || String(item.provider || "") === "apps")
            kind = "app";
        else if (kindLabel === "Omarchy" || String(item.provider || "") === "oma")
            kind = "omarchy-action";
        else
            continue;
        var id = plainLine(item.id, 200);
        if (!id)
            continue;
        var desktopId = "";
        if (kind === "app") {
            desktopId = id.indexOf("apps:") === 0 ? id.slice(5) : plainLine(item.desktopId || "", 200);
            if (desktopId && !/^[A-Za-z0-9._@+-]+$/.test(desktopId))
                desktopId = "";
        }
        var icon = item.icon ? plainLine(item.icon, 400) : "";
        rows.push({
            source: "omarchycast",
            kind: kind,
            id: id,
            desktopId: desktopId,
            title: plainLine(item.title),
            subtitle: plainLine(item.subtitle || item.accessory),
            typeLabel: plainLine(item.kind || (kind === "app" ? "Application" : "Command"), 40),
            glyph: plainLine(item.glyph, 8),
            glyphFont: "",
            iconName: icon
        });
        if (rows.length >= 40)
            break;
    }
    return { ok: true, rows: finalizeRows(rows) };
}
