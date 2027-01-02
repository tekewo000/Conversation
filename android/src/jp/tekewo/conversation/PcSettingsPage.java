package jp.tekewo.conversation;

import android.os.Handler;
import android.os.Looper;
import java.io.IOException;
import java.net.SocketTimeoutException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class PcSettingsPage {
    private static final String PAGE = "pc-response";
    private static final String USAGE_URL = "https://chatgpt.com/settings/usage";
    private static final String SAVED = "PC に保存しました";
    private static final long POLL_INTERVAL = 8000;
    private final ComposeUi compose;
    private final Runnable openUsage;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final Handler timer = new Handler(Looper.getMainLooper());
    private final Runnable poll = this::poll;
    private PcClient client;
    private PcSettings saved, draft;
    private boolean busy, checking, stale, resumed, closed;
    private String status = "";

    PcSettingsPage(ComposeUi compose, Runnable openUsage) {
        this.compose = compose;
        this.openUsage = openUsage;
    }

    void show(PcClient client) {
        if (this.client != client) {
            this.client = client;
            saved = draft = null;
            busy = checking = stale = false;
            status = "";
        }
        render();
        if (!dirty()) request(false);
        armPoll();
    }

    void setResumed(boolean resumed) {
        this.resumed = resumed;
        if (resumed && pageVisible()) poll();
        else armPoll();
    }

    void close() {
        closed = true;
        timer.removeCallbacks(poll);
        worker.shutdownNow();
    }

    private boolean dirty() { return draft != null && !draft.equals(saved); }
    private boolean pageVisible() { return compose.isPageVisible(PAGE, compose.getPageVersion()); }

    private void armPoll() {
        timer.removeCallbacks(poll);
        if (resumed && client != null && compose.getPageKey().equals(PAGE)) timer.postDelayed(poll, POLL_INTERVAL);
    }

    private void poll() {
        if (!resumed || !pageVisible() || client == null || busy || checking || dirty()) {
            armPoll();
            return;
        }
        PcClient target = client;
        PcSettings previous = saved;
        int version = compose.getPageVersion();
        checking = true;
        worker.execute(() -> {
            try {
                PcSettings value = target.settings();
                timer.post(() -> completePoll(target, previous, version, value, ""));
            } catch (Exception error) {
                timer.post(() -> completePoll(target, previous, version, null, connectionError(error)));
            }
        });
    }

    private void completePoll(PcClient target, PcSettings previous, int version, PcSettings value, String error) {
        if (closed || client != target) return;
        checking = false;
        if (resumed && compose.isPageVisible(PAGE, version) && !busy && !dirty() && saved == previous) {
            if (value == null) {
                if (!status.equals(error)) { status = error; render(); }
            } else if (!value.equals(saved) || (!status.isEmpty() && !status.equals(SAVED))) {
                saved = draft = value;
                stale = false;
                status = "";
                render();
            }
        }
        armPoll();
    }

    private void request(boolean write) {
        PcClient target = client;
        if (target == null || busy || (write && !canSave())) return;
        PcSettings pending = draft;
        busy = true;
        status = "";
        render();
        worker.execute(() -> {
            try {
                PcSettings value = write ? target.saveSettings(pending) : target.settings(true);
                timer.post(() -> finishRequest(target, value, write ? SAVED : "", false));
            } catch (PcClient.SettingsConflict conflict) {
                timer.post(() -> finishRequest(target, null,
                        "PC の設定が更新されました。編集内容を確認してから、PC の最新の設定を読み込んでください。", true));
            } catch (Exception error) {
                timer.post(() -> finishRequest(target, null, connectionError(error), false));
            }
        });
    }

    private void finishRequest(PcClient target, PcSettings value, String feedback, boolean conflict) {
        if (closed || client != target) return;
        busy = false;
        status = feedback;
        if (value != null) { saved = draft = value; stale = false; }
        else if (conflict) stale = true;
        if (pageVisible()) render();
        armPoll();
    }

    private static String connectionError(Exception error) {
        if (error instanceof SocketTimeoutException) return "PC の応答がタイムアウトしました。再読み込みしてお試しください。";
        String detail = error.getMessage();
        if (detail == null) detail = "";
        if (error instanceof IOException && detail.startsWith("PC ")) return detail;
        return switch (detail) {
            case "Unknown request." -> "PC ホストをモデル設定に対応したバージョンに更新してください。";
            case "This operation requires mutual pairing." -> "PC の端末接続用トークンを確認し、接続を設定し直してください。";
            case "The selected model, Effort, or Fast setting is unavailable." ->
                    "選んだモデル、Effort、または Fast は利用できません。PC から再読み込みしてください。";
            case "Provide both models, Effort values, Fast settings, and the settings revision." ->
                    "会話用と記憶整理用のモデルを選び、設定を確認してもう一度保存してください。";
            case "Could not save the model settings.", "Could not update the model settings revision." ->
                    "PC にモデル設定を保存できませんでした。PC ホストの保存先を確認してください。";
            default -> "PC のモデル設定を処理できません。接続を確認して再試行してください。";
        };
    }

    private boolean canSave() {
        return dirty() && !stale && valid(draft.reply(), saved.reply()) && valid(draft.memory(), saved.memory());
    }

    private boolean valid(PcSettings.Selection selection, PcSettings.Selection previous) {
        if (selection.model().isEmpty()) return false;
        PcSettings.Model model = draft.model(selection.model());
        return selection.equals(previous) || (model != null && model.supports(selection));
    }

    private void render() {
        ComposeUi.Panel panel = new ComposeUi.Panel("PC のモデルと応答");
        panel.key = PAGE;
        panel.onResume = this::render;
        panel.loading = busy;
        panel.message = status;
        if (client == null) panel.message = "PC 接続を設定してください。";
        if (draft != null) {
            if (status.isEmpty() && !busy) {
                if (draft.models().isEmpty()) panel.message = "利用できるモデルがありません。PC の ChatGPT 接続を確認してください。";
                else if (draft.reply().model().isEmpty() || draft.memory().model().isEmpty())
                    panel.message = "会話用と記憶整理用のモデルを選択してください。";
                else if (draft.reply().model().startsWith("agy:"))
                    panel.message = "Antigravity の返信はテキスト専用です。Antigravity 内の会話を引き継ぎます。";
            }
            addRole(panel, false);
            addRole(panel, true);
            if (dirty()) {
                ComposeUi.Row save = row("PC に保存", "", () -> request(true), "");
                save.enabled = !busy && canSave();
                panel.rows.add(save);
            }
        }
        if (client != null && !busy) panel.rows.add(row(dirty() ? "変更を取り消して再読み込み" : "PC から再読み込み", "",
                () -> request(false), ""));
        if (saved != null && USAGE_URL.equals(saved.usage())) panel.rows.add(row("ChatGPT の利用状況を確認", "", openUsage, ""));
        compose.showPage(panel);
    }

    private static ComposeUi.Row row(String label, String value, Runnable action, String section) {
        ComposeUi.Row row = new ComposeUi.Row(label, action);
        row.description = value;
        row.section = section;
        return row;
    }

    private void addRole(ComposeUi.Panel panel, boolean memory) {
        PcSettings.Selection selection = draft.selection(memory);
        PcSettings.Model model = draft.model(selection.model());
        String group = memory ? "記憶整理" : "会話";
        String label = group + "用";
        String name = model != null ? model.label() : selection.model().isEmpty() ? "モデルを選択" : selection.model() + "（現在は利用不可）";
        ComposeUi.Panel models = choices(label + "モデル");
        for (PcSettings.Model option : draft.models()) {
            addChoice(models, option.label(), option.id().equals(selection.model()), memory, option.select(selection),
                    memory || draft.antigravityModels().isEmpty() ? "" : "ChatGPT");
        }
        if (!memory) {
            for (PcSettings.Model option : draft.antigravityModels()) {
                addChoice(models, option.label(), option.id().equals(selection.model()), false, option.select(selection), "Antigravity");
            }
            if (!draft.antigravityStatus().isEmpty()) models.message = draft.antigravityStatus();
        }
        ComposeUi.Row modelRow = row(label + "モデル", name, () -> compose.show(models), group);
        modelRow.enabled = !busy && (!draft.models().isEmpty() || (!memory && !draft.antigravityModels().isEmpty()));
        panel.rows.add(modelRow);

        // Antigravity's model entries already include the thinking level.
        if (!memory && selection.model().startsWith("agy:")) return;

        boolean effortAvailable = model != null && !model.efforts().isEmpty();
        String effort = selection.effort().isEmpty() ? "既定" : selection.effort();
        ComposeUi.Panel efforts = choices(label + "Effort");
        addChoice(efforts, "既定（モデルに任せる）", selection.effort().isEmpty(), memory,
                new PcSettings.Selection(selection.model(), "", selection.fast()), "");
        if (effortAvailable) for (String level : model.efforts()) {
            addChoice(efforts, level, level.equals(selection.effort()), memory,
                    new PcSettings.Selection(selection.model(), level, selection.fast()), "");
        }
        ComposeUi.Row effortRow = row(label + "Effort", effortAvailable ? effort : effort + " · 変更不可", () -> compose.show(efforts), group);
        effortRow.enabled = !busy && effortAvailable;
        panel.rows.add(effortRow);

        boolean fastAvailable = model != null && model.fast();
        String fast = selection.fast() ? "On" : "Off";
        ComposeUi.Row fastRow = row(label + "Fast", fastAvailable ? fast : fast + " · 変更不可", () -> {
            update(memory, new PcSettings.Selection(selection.model(), selection.effort(), !selection.fast()));
        }, group);
        fastRow.toggle = true;
        fastRow.checked = selection.fast();
        fastRow.enabled = !busy && fastAvailable;
        panel.rows.add(fastRow);
    }

    private ComposeUi.Panel choices(String title) {
        ComposeUi.Panel panel = new ComposeUi.Panel(title);
        panel.choices = true;
        panel.onDismiss = this::render;
        return panel;
    }

    private void addChoice(ComposeUi.Panel panel, String label, boolean checked, boolean memory, PcSettings.Selection value, String section) {
        ComposeUi.Row row = new ComposeUi.Row(label, () -> update(memory, value));
        row.checked = checked;
        row.section = section;
        panel.rows.add(row);
    }

    private void update(boolean memory, PcSettings.Selection value) {
        if (busy) return;
        draft = draft.withSelection(memory, value);
        if (!stale) status = "";
        render();
    }
}
