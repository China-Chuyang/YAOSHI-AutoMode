using System;
using System.Collections;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Windows.Forms;
using System.Web.Script.Serialization;

namespace YaoshiAutoMode
{
    internal sealed class TrayApplication : ApplicationContext
    {
        private readonly string root;
        private readonly string logDir;
        private readonly string logPath;
        private readonly string daemonPath;
        private readonly string scannerPath;
        private readonly string autoLogPath;
        private readonly string switcherPath;
        private readonly string configPath;
        private readonly string statePath;
        private readonly string pidPath;
        private readonly string pausePath;
        private readonly string psPath;
        private readonly NotifyIcon notify;
        private readonly ContextMenuStrip menu;
        private readonly ToolStripMenuItem statusItem;
        private readonly ToolStripMenuItem toggleItem;
        private ToolStripMenuItem scanNowItem;
        private readonly BackgroundWorker scanWorker;
        private readonly System.Windows.Forms.Timer timer;
        private readonly Mutex mutex;
        private bool ownsMutex;
        private bool paused;
        private bool exiting;
        private DateTime lastStart = DateTime.MinValue;
        private bool autoScanEnabled = true;
        private int autoScanIntervalMinutes = 30;
        private DateTime nextAutoScanAt = DateTime.MaxValue;
        private bool pendingManualScan;

        public bool IsPrimary { get { return ownsMutex; } }

        public TrayApplication()
        {
            root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "YAOSHI-AutoMode");
            logDir = Path.Combine(root, "logs");
            logPath = Path.Combine(logDir, "tray.log");
            daemonPath = Path.Combine(root, "YAOSHI-AutoMode-Auto.ps1");
            scannerPath = Path.Combine(root, "Scan-Games.ps1");
            autoLogPath = Path.Combine(logDir, "auto-mode.log");
            switcherPath = Path.Combine(root, "YAOSHI-AutoMode.ps1");
            configPath = Path.Combine(root, "games.json");
            statePath = Path.Combine(root, "runtime-state.json");
            pidPath = Path.Combine(root, "daemon.pid");
            pausePath = Path.Combine(root, "pause.flag");
            paused = File.Exists(pausePath);
            psPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
            Directory.CreateDirectory(logDir);

            bool createdNew;
            mutex = new Mutex(true, "Local\\YAOSHI_AutoMode_NativeTray", out createdNew);
            ownsMutex = createdNew;
            if (!ownsMutex) return;

            menu = new ContextMenuStrip();
            ToolStripMenuItem title = new ToolStripMenuItem("YAOSHI Auto Mode");
            title.Enabled = false;
            menu.Items.Add(title);
            statusItem = new ToolStripMenuItem("\u81ea\u52a8\u68c0\u6d4b\uff1a\u6b63\u5728\u542f\u52a8");
            statusItem.Enabled = false;
            menu.Items.Add(statusItem);
            menu.Items.Add(new ToolStripSeparator());

            toggleItem = new ToolStripMenuItem("\u505c\u6b62\u7a0b\u5e8f (\u6682\u505c\u81ea\u52a8\u5207\u6362)");
            toggleItem.Click += delegate { ToggleMonitor(); };
            menu.Items.Add(toggleItem);

            ToolStripMenuItem restartItem = new ToolStripMenuItem("\u91cd\u65b0\u542f\u52a8\u68c0\u6d4b\u7a0b\u5e8f");
            restartItem.Click += delegate { RestartMonitor(); };
            menu.Items.Add(restartItem);

            scanWorker = new BackgroundWorker();
            scanWorker.DoWork += ScanWorkerDoWork;
            scanWorker.RunWorkerCompleted += ScanWorkerCompleted;
            scanNowItem = new ToolStripMenuItem("\u626b\u63cf\u5e76\u9009\u62e9\u8981\u6dfb\u52a0\u7684\u5e94\u7528\u7a0b\u5e8f");
            scanNowItem.Click += delegate { ScanGamesNow(); };
            menu.Items.Add(scanNowItem);
            menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem modeMenu = new ToolStripMenuItem("\u624b\u52a8\u5207\u6362\u6027\u80fd\u6a21\u5f0f");
            ToolStripMenuItem office = new ToolStripMenuItem("\u529e\u516c\u6a21\u5f0f");
            office.Click += delegate { InvokeMode("office", "\u529e\u516c\u6a21\u5f0f"); };
            ToolStripMenuItem balanced = new ToolStripMenuItem("\u5747\u8861\u6a21\u5f0f");
            balanced.Click += delegate { InvokeMode("balanced", "\u5747\u8861\u6a21\u5f0f"); };
            ToolStripMenuItem turbo = new ToolStripMenuItem("\u72c2\u66b4\u6a21\u5f0f");
            turbo.Click += delegate { InvokeMode("turbo", "\u72c2\u66b4\u6a21\u5f0f"); };
            modeMenu.DropDownItems.Add(office);
            modeMenu.DropDownItems.Add(balanced);
            modeMenu.DropDownItems.Add(turbo);
            menu.Items.Add(modeMenu);
            menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem games = new ToolStripMenuItem("\u6253\u5f00\u6e38\u620f\u540d\u5355 (games.json)");
            games.Click += delegate { OpenFile(configPath); };
            menu.Items.Add(games);
            ToolStripMenuItem log = new ToolStripMenuItem("\u6253\u5f00\u81ea\u52a8\u5316\u65e5\u5fd7");
            log.Click += delegate { OpenFile(Path.Combine(logDir, "auto-mode.log")); };
            menu.Items.Add(log);
            ToolStripMenuItem trayLog = new ToolStripMenuItem("\u6253\u5f00\u6258\u76d8\u7a0b\u5e8f\u65e5\u5fd7");
            trayLog.Click += delegate { OpenFile(logPath); };
            menu.Items.Add(trayLog);
            menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem exit = new ToolStripMenuItem("\u9000\u51fa\u6258\u76d8\u7a0b\u5e8f\u5e76\u505c\u6b62\u68c0\u6d4b");
            exit.Click += delegate { ExitApplication(); };
            menu.Items.Add(exit);

            notify = new NotifyIcon();
            string iconPath = Path.Combine(root, "YAOSHI.ico");
            notify.Icon = File.Exists(iconPath) ? new Icon(iconPath) : SystemIcons.Application;
            notify.Text = "YAOSHI Auto Mode - \u540e\u53f0\u68c0\u6d4b\u8fd0\u884c\u4e2d";
            notify.ContextMenuStrip = menu;
            notify.Visible = true;
            LoadAutoScanSettings();
            notify.DoubleClick += delegate
            {
                notify.BalloonTipTitle = "YAOSHI Auto Mode";
                notify.BalloonTipText = IsDaemonRunning() ? "\u6e38\u620f\u81ea\u52a8\u68c0\u6d4b\u6b63\u5728\u8fd0\u884c\u3002" : "\u81ea\u52a8\u68c0\u6d4b\u672a\u8fd0\u884c\uff0c\u8bf7\u53f3\u952e\u6258\u76d8\u56fe\u6807\u542f\u52a8\u3002";
                notify.BalloonTipIcon = ToolTipIcon.Info;
                notify.ShowBalloonTip(2500);
            };

            timer = new System.Windows.Forms.Timer();
            timer.Interval = 4000;
            timer.Tick += delegate { TimerTick(); };
            StartDaemon();
            UpdateStatus();
            timer.Start();
            if (autoScanEnabled)
            {
                nextAutoScanAt = DateTime.Now.AddSeconds(8);
                Log("Automatic game discovery is enabled; startup scan scheduled.");
            }
            else
            {
                nextAutoScanAt = DateTime.MaxValue;
                Log("Automatic game discovery is disabled in games.json; manual scan remains available.");
            }
            Log("Native tray application started.");
        }

        private void LoadAutoScanSettings()
        {
            autoScanEnabled = true;
            autoScanIntervalMinutes = 30;
            try
            {
                if (!File.Exists(configPath)) return;
                JavaScriptSerializer serializer = new JavaScriptSerializer();
                object rootObj = serializer.DeserializeObject(File.ReadAllText(configPath));
                Dictionary<string, object> rootDict = rootObj as Dictionary<string, object>;
                if (rootDict == null) return;
                object discoveryObj;
                if (!rootDict.TryGetValue("AutoDiscovery", out discoveryObj)) return;
                Dictionary<string, object> discovery = discoveryObj as Dictionary<string, object>;
                if (discovery == null) return;
                object enabled;
                if (discovery.TryGetValue("Enabled", out enabled)) autoScanEnabled = Convert.ToBoolean(enabled);
                object interval;
                if (discovery.TryGetValue("ScanIntervalMinutes", out interval))
                    autoScanIntervalMinutes = Math.Max(5, Math.Min(1440, Convert.ToInt32(interval)));
            }
            catch (Exception ex)
            {
                autoScanEnabled = false;
                Log("Could not read AutoDiscovery settings; automatic scans disabled for safety: " + ex.Message);
            }
        }

        private void Log(string message)
        {
            try { File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " [INFO] " + message + Environment.NewLine); }
            catch { }
        }

        private int ReadDaemonPid()
        {
            try { if (File.Exists(pidPath)) return Int32.Parse(File.ReadAllText(pidPath).Trim()); }
            catch { }
            return 0;
        }

        private bool IsDaemonRunning()
        {
            int id = ReadDaemonPid();
            if (id <= 0) return false;
            try
            {
                using (Process p = Process.GetProcessById(id))
                    return !p.HasExited && String.Equals(p.ProcessName, "powershell", StringComparison.OrdinalIgnoreCase);
            }
            catch { return false; }
        }

        private void StartDaemon()
        {
            if (IsDaemonRunning()) { Log("Game monitor already running."); return; }
            if (!File.Exists(daemonPath))
            {
                MessageBox.Show("\u627e\u4e0d\u5230\u6e38\u620f\u68c0\u6d4b\u811a\u672c\uff1a" + daemonPath, "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            try
            {
                try { if (File.Exists(pidPath)) File.Delete(pidPath); } catch { }
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = psPath;
                psi.Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + daemonPath + "\"";
                psi.WorkingDirectory = root;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                Process p = Process.Start(psi);
                lastStart = DateTime.Now;
                Log("Started detached hidden game monitor; process id=" + (p == null ? "unknown" : p.Id.ToString()));
                if (p != null) p.Dispose();
            }
            catch (Exception ex) { Log("Failed to start game monitor: " + ex.Message); }
        }

        private bool HasManagedGameRunning()
        {
            if (File.Exists(statePath)) return true;
            try
            {
                if (!File.Exists(configPath)) return false;
                JavaScriptSerializer serializer = new JavaScriptSerializer();
                object rootObj = serializer.DeserializeObject(File.ReadAllText(configPath));
                Dictionary<string, object> rootDict = rootObj as Dictionary<string, object>;
                if (rootDict == null || !rootDict.ContainsKey("Games")) return false;
                IEnumerable games = rootDict["Games"] as IEnumerable;
                if (games == null) return false;
                foreach (object item in games)
                {
                    Dictionary<string, object> game = item as Dictionary<string, object>;
                    if (game == null) continue;
                    object enabledObj, processObj;
                    if (!game.TryGetValue("Enabled", out enabledObj) || !game.TryGetValue("ProcessName", out processObj)) continue;
                    if (!Convert.ToBoolean(enabledObj)) continue;
                    string name = Convert.ToString(processObj);
                    if (String.IsNullOrWhiteSpace(name)) continue;
                    if (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) name = Path.GetFileNameWithoutExtension(name);
                    Process[] found = Process.GetProcessesByName(name);
                    bool alive = found.Length > 0;
                    foreach (Process p in found) p.Dispose();
                    if (alive) return true;
                }
            }
            catch (Exception ex) { Log("Could not check running games: " + ex.Message); return true; }
            return false;
        }

        private bool ConfirmSafeToStop()
        {
            if (HasManagedGameRunning())
            {
                MessageBox.Show("\u68c0\u6d4b\u5230\u53d7\u7ba1\u6e38\u620f\u4ecd\u5728\u8fd0\u884c\uff0c\u6216\u5b58\u5728\u6a21\u5f0f\u6062\u590d\u72b6\u6001\u3002\u8bf7\u5148\u9000\u51fa\u6240\u6709\u53d7\u7ba1\u6e38\u620f\uff0c\u7b49\u5f85\u6062\u590d\u539f\u6a21\u5f0f\u540e\u518d\u64cd\u4f5c\u3002", "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return false;
            }
            return true;
        }

        private void StopDaemon()
        {
            int id = ReadDaemonPid();
            if (id > 0)
            {
                try
                {
                    using (Process p = Process.GetProcessById(id))
                    {
                        if (String.Equals(p.ProcessName, "powershell", StringComparison.OrdinalIgnoreCase))
                        {
                            p.Kill();
                            p.WaitForExit(5000);
                        }
                    }
                }
                catch { }
            }
            try { if (File.Exists(pidPath)) File.Delete(pidPath); } catch { }
            Log("Game monitor stopped.");
        }

        private void ToggleMonitor()
        {
            try
            {
                if (!paused)
                {
                    File.WriteAllText(pausePath, DateTime.Now.ToString("o"), System.Text.Encoding.UTF8);
                    paused = true;
                    Log("Automatic mode switching paused; daemon will restore the saved pre-game mode before suspending.");
                }
                else
                {
                    try { if (File.Exists(pausePath)) File.Delete(pausePath); } catch { }
                    paused = false;
                    if (!IsDaemonRunning()) StartDaemon();
                    Log("Automatic mode switching resumed.");
                }
            }
            catch (Exception ex)
            {
                Log("Could not change pause state: " + ex.Message);
                MessageBox.Show(ex.Message, "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            UpdateStatus();
        }

        private void RestartMonitor()
        {
            StopDaemon();
            try { if (File.Exists(pausePath)) File.Delete(pausePath); } catch { }
            paused = false;
            StartDaemon();
            UpdateStatus();
        }

        private void ScanGamesNow()
        {
            StartGameScan(true);
        }

        private void StartGameScan(bool manual)
        {
            if (scanWorker.IsBusy)
            {
                if (manual)
                {
                    notify.BalloonTipTitle = "YAOSHI Auto Mode";
                    notify.BalloonTipText = "\u672c\u5730\u6e38\u620f\u5e93\u626b\u63cf\u5df2\u7ecf\u5728\u8fdb\u884c\u4e2d\u3002";
                    notify.BalloonTipIcon = ToolTipIcon.Info;
                    notify.ShowBalloonTip(2200);
                }
                return;
            }
            if (!File.Exists(scannerPath))
            {
                Log((manual ? "Manual" : "Automatic") + " game scan failed: Scan-Games.ps1 is missing at " + scannerPath);
                if (manual) MessageBox.Show("\u627e\u4e0d\u5230\u6e38\u620f\u626b\u63cf\u811a\u672c\uff1a" + scannerPath + "\r\n\u8bf7\u91cd\u65b0\u5b89\u88c5\u672c\u7248\u672c\u3002", "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            pendingManualScan = manual;
            if (manual)
            {
                scanNowItem.Enabled = false;
                scanNowItem.Text = "\u626b\u63cf\u5e76\u9009\u62e9\u8981\u6dfb\u52a0\u7684\u5e94\u7528\u7a0b\u5e8f";
                Log("Manual local game discovery scan requested from tray menu.");
            }
            else
            {
                Log("Automatic local game discovery scan started.");
            }
            try
            {
                scanWorker.RunWorkerAsync(manual);
            }
            catch (Exception ex)
            {
                scanNowItem.Enabled = true;
                scanNowItem.Text = "\u626b\u63cf\u5e76\u9009\u62e9\u8981\u6dfb\u52a0\u7684\u5e94\u7528\u7a0b\u5e8f";
                Log("Could not start game scan: " + ex.Message);
                if (manual) MessageBox.Show(ex.Message, "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private void ScanWorkerDoWork(object sender, DoWorkEventArgs e)
        {
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = psPath;
            bool manual = e.Argument != null && Convert.ToBoolean(e.Argument);
            psi.Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + scannerPath + "\" -Quiet" + (manual ? " -Manual" : "");
            psi.WorkingDirectory = root;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WindowStyle = ProcessWindowStyle.Hidden;
            using (Process p = Process.Start(psi))
            {
                if (p == null) throw new InvalidOperationException("PowerShell game scanner could not be started.");
                if (!p.WaitForExit(10 * 60 * 1000))
                {
                    try { p.Kill(); } catch { }
                    throw new TimeoutException("\u672c\u5730\u6e38\u620f\u5e93\u626b\u63cf\u8d85\u8fc7 10 \u5206\u949f\uff0c\u5df2\u505c\u6b62\u672c\u6b21\u626b\u63cf\u3002");
                }
                e.Result = p.ExitCode;
            }
        }

        private string GetLatestScanSummary()
        {
            try
            {
                if (File.Exists(autoLogPath))
                {
                    string[] lines = File.ReadAllLines(autoLogPath, System.Text.Encoding.UTF8);
                    for (int i = lines.Length - 1; i >= 0; i--)
                    {
                        if (lines[i].IndexOf("[GameScan]", StringComparison.OrdinalIgnoreCase) >= 0 &&
                            (lines[i].IndexOf("Scan complete", StringComparison.OrdinalIgnoreCase) >= 0 ||
                             lines[i].IndexOf("\u626b\u63cf\u5b8c\u6210", StringComparison.OrdinalIgnoreCase) >= 0))
                        {
                            string value = lines[i];
                            int marker = value.IndexOf("[GameScan]", StringComparison.OrdinalIgnoreCase);
                            if (marker >= 0) value = value.Substring(marker + "[GameScan]".Length).Trim();
                            if (value.Length > 180) value = value.Substring(0, 177) + "...";
                            return value;
                        }
                    }
                }
            }
            catch (Exception ex) { Log("Could not read game scan summary: " + ex.Message); }
            return "\u626b\u63cf\u5df2\u5b8c\u6210\uff1b\u7ed3\u679c\u5df2\u5199\u5165 games.json\uff0c\u8be6\u60c5\u8bf7\u67e5\u770b\u81ea\u52a8\u5316\u65e5\u5fd7\u3002";
        }

        private void ScanWorkerCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            bool manual = pendingManualScan;
            pendingManualScan = false;
            scanNowItem.Enabled = true;
            scanNowItem.Text = "\u626b\u63cf\u5e76\u9009\u62e9\u8981\u6dfb\u52a0\u7684\u5e94\u7528\u7a0b\u5e8f";
            LoadAutoScanSettings();
            nextAutoScanAt = autoScanEnabled ? DateTime.Now.AddMinutes(autoScanIntervalMinutes) : DateTime.MaxValue;
            if (e.Error != null)
            {
                Log((manual ? "Manual" : "Automatic") + " game scan failed: " + e.Error.Message);
                if (manual)
                {
                    notify.BalloonTipTitle = "\u672c\u5730\u6e38\u620f\u626b\u63cf\u5931\u8d25";
                    notify.BalloonTipText = "\u8bf7\u67e5\u770b\u81ea\u52a8\u5316\u65e5\u5fd7\u6216\u6258\u76d8\u65e5\u5fd7\u3002";
                    notify.BalloonTipIcon = ToolTipIcon.Error;
                    notify.ShowBalloonTip(3500);
                }
                return;
            }
            int code = Convert.ToInt32(e.Result);
            if (code == 0)
            {
                string summary = GetLatestScanSummary();
                Log((manual ? "Manual" : "Automatic") + " game scan completed. " + summary);
                if (manual)
                {
                    notify.BalloonTipTitle = "\u672c\u5730\u6e38\u620f\u626b\u63cf\u5b8c\u6210";
                    notify.BalloonTipText = summary;
                    notify.BalloonTipIcon = ToolTipIcon.Info;
                    notify.ShowBalloonTip(4500);
                    ShowDiscoveredGames();
                }
            }
            else
            {
                Log((manual ? "Manual" : "Automatic") + " game scan returned exit code " + code + ".");
                if (manual)
                {
                    notify.BalloonTipTitle = "\u672c\u5730\u6e38\u620f\u626b\u63cf\u672a\u5b8c\u6210";
                    notify.BalloonTipText = code == 2 ? "\u5df2\u6709\u4e00\u6b21\u6e38\u620f\u5e93\u626b\u63cf\u6b63\u5728\u8fd0\u884c\uff0c\u8bf7\u7a0d\u540e\u67e5\u770b\u65e5\u5fd7\u3002" : "\u626b\u63cf\u5931\u8d25\uff0c\u8bf7\u67e5\u770b\u81ea\u52a8\u5316\u65e5\u5fd7\u3002";
                    notify.BalloonTipIcon = ToolTipIcon.Warning;
                    notify.ShowBalloonTip(3500);
                }
            }
        }

        private void ShowDiscoveredGames()
        {
            try
            {
                JavaScriptSerializer serializer = new JavaScriptSerializer();
                Dictionary<string, object> rootObject = serializer.DeserializeObject(File.ReadAllText(configPath, System.Text.Encoding.UTF8)) as Dictionary<string, object>;
                if (rootObject == null) throw new InvalidDataException("games.json \u683c\u5f0f\u65e0\u6548\u3002");
                ArrayList games = rootObject["Games"] as ArrayList;
                if (games == null) throw new InvalidDataException("games.json \u7684 Games \u6570\u7ec4\u65e0\u6548\u3002");
                List<Dictionary<string, object>> found = new List<Dictionary<string, object>>();
                foreach (object item in games)
                {
                    Dictionary<string, object> game = item as Dictionary<string, object>;
                    object flag;
                    if (game != null && game.TryGetValue("AutoDiscovered", out flag) && Convert.ToBoolean(flag)) found.Add(game);
                }
                if (found.Count == 0)
                {
                    MessageBox.Show("\u6ca1\u6709\u53d1\u73b0\u53ef\u6dfb\u52a0\u7684\u5e94\u7528\u7a0b\u5e8f\u3002", "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
                using (Form form = new Form())
                using (CheckedListBox list = new CheckedListBox())
                using (Label hint = new Label())
                using (Button save = new Button())
                using (Button cancel = new Button())
                {
                    form.Text = "\u9009\u62e9\u8981\u6dfb\u52a0\u5230\u81ea\u52a8\u68c0\u6d4b\u7684\u5e94\u7528\u7a0b\u5e8f";
                    form.Width = 650; form.Height = 520; form.StartPosition = FormStartPosition.CenterScreen;
                    hint.Text = "\u52fe\u9009\u8981\u76d1\u63a7\u7684\u7a0b\u5e8f\uff0c\u70b9\u51fb\u201c\u4fdd\u5b58\u9009\u62e9\u201d\u3002\u53d6\u6d88\u52fe\u9009\u4f1a\u505c\u7528\u5bf9\u5e94\u626b\u63cf\u53d1\u73b0\u9879\u3002";
                    hint.SetBounds(12, 12, 610, 42);
                    list.SetBounds(12, 60, 610, 370); list.CheckOnClick = true;
                    foreach (Dictionary<string, object> game in found)
                    {
                        string name = Convert.ToString(game.ContainsKey("Name") ? game["Name"] : "\u672a\u77e5\u5e94\u7528");
                        string process = Convert.ToString(game.ContainsKey("ProcessName") ? game["ProcessName"] : "");
                        string path = Convert.ToString(game.ContainsKey("InstallDir") ? game["InstallDir"] : "");
                        bool enabled = game.ContainsKey("Enabled") && Convert.ToBoolean(game["Enabled"]);
                        list.Items.Add(new GameChoice(game, name + " [" + process + "] \u2014 " + path), enabled);
                    }
                    save.Text = "\u4fdd\u5b58\u9009\u62e9"; save.SetBounds(402, 440, 100, 30); save.DialogResult = DialogResult.OK;
                    cancel.Text = "\u53d6\u6d88"; cancel.SetBounds(512, 440, 100, 30); cancel.DialogResult = DialogResult.Cancel;
                    form.Controls.Add(hint); form.Controls.Add(list); form.Controls.Add(save); form.Controls.Add(cancel);
                    form.AcceptButton = save; form.CancelButton = cancel;
                    if (form.ShowDialog() != DialogResult.OK) return;
                    for (int i = 0; i < list.Items.Count; i++)
                    {
                        GameChoice choice = (GameChoice)list.Items[i];
                        choice.Game["Enabled"] = list.GetItemChecked(i);
                    }
                }
                string json = serializer.Serialize(rootObject);
                string temp = configPath + ".tray.tmp";
                File.WriteAllText(temp, json, new System.Text.UTF8Encoding(true));
                if (File.Exists(configPath)) File.Replace(temp, configPath, null); else File.Move(temp, configPath);
                Log("Saved application selection from tray dialog.");
                notify.BalloonTipTitle = "YAOSHI Auto Mode";
                notify.BalloonTipText = "\u5e94\u7528\u7a0b\u5e8f\u9009\u62e9\u5df2\u4fdd\u5b58\uff0c\u540e\u53f0\u76d1\u63a7\u5c06\u81ea\u52a8\u91cd\u65b0\u52a0\u8f7d\u540d\u5355\u3002";
                notify.BalloonTipIcon = ToolTipIcon.Info;
                notify.ShowBalloonTip(2500);
            }
            catch (Exception ex)
            {
                Log("Could not save discovered application selection: " + ex.Message);
                MessageBox.Show("\u8bfb\u53d6\u6216\u4fdd\u5b58\u5e94\u7528\u7a0b\u5e8f\u540d\u5355\u5931\u8d25\uff1a" + ex.Message, "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private sealed class GameChoice
        {
            public readonly Dictionary<string, object> Game;
            public readonly string Display;
            public GameChoice(Dictionary<string, object> game, string display) { Game = game; Display = display; }
            public override string ToString() { return Display; }
        }

        private void InvokeMode(string mode, string label)
        {
            if (!File.Exists(switcherPath))
            {
                MessageBox.Show("\u627e\u4e0d\u5230\u6a21\u5f0f\u5207\u6362\u811a\u672c\uff1a" + switcherPath, "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = psPath;
                psi.Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + switcherPath + "\" -Mode " + mode;
                psi.WorkingDirectory = root;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                using (Process p = Process.Start(psi))
                {
                    if (p == null || !p.WaitForExit(30000))
                    {
                        MessageBox.Show("\u6a21\u5f0f\u5207\u6362\u8d85\u65f6\uff0c\u8bf7\u67e5\u770b\u81ea\u52a8\u5316\u65e5\u5fd7\u3002", "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        return;
                    }
                    if (p.ExitCode != 0)
                    {
                        MessageBox.Show("\u6a21\u5f0f\u5207\u6362\u5931\u8d25\uff0c\u9000\u51fa\u7801=" + p.ExitCode + "\u3002\u8bf7\u67e5\u770b\u81ea\u52a8\u5316\u65e5\u5fd7\u3002", "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error);
                        Log("Mode switch failed: " + mode + ", exit=" + p.ExitCode);
                        return;
                    }
                }
                Log("Manual mode switch succeeded: " + mode);
                notify.BalloonTipTitle = "YAOSHI Auto Mode";
                notify.BalloonTipText = "\u5df2\u5207\u6362\u5230" + label;
                notify.BalloonTipIcon = ToolTipIcon.Info;
                notify.ShowBalloonTip(2200);
            }
            catch (Exception ex) { Log("Manual mode switch exception: " + ex.Message); MessageBox.Show(ex.Message, "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        private void OpenFile(string path)
        {
            if (!File.Exists(path)) { MessageBox.Show("\u6587\u4ef6\u4e0d\u5b58\u5728\uff1a" + path, "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
            try { Process.Start("notepad.exe", "\"" + path + "\""); }
            catch (Exception ex) { MessageBox.Show(ex.Message, "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        private void UpdateStatus()
        {
            bool running = IsDaemonRunning();
            if (File.Exists(pausePath)) paused = true;
            statusItem.Text = paused ? "\u81ea\u52a8\u5207\u6362\uff1a\u5df2\u6682\u505c" : (running ? "\u81ea\u52a8\u5207\u6362\uff1a\u8fd0\u884c\u4e2d" : "\u81ea\u52a8\u5207\u6362\uff1a\u672a\u8fd0\u884c");
            toggleItem.Text = paused ? "\u6062\u590d\u81ea\u52a8\u5207\u6362" : "\u505c\u6b62\u7a0b\u5e8f (\u6682\u505c\u81ea\u52a8\u5207\u6362)";
            notify.Text = paused ? "YAOSHI Auto Mode - \u81ea\u52a8\u5207\u6362\u5df2\u6682\u505c" : (running ? "YAOSHI Auto Mode - \u68c0\u6d4b\u8fd0\u884c\u4e2d" : "YAOSHI Auto Mode - \u68c0\u6d4b\u672a\u8fd0\u884c");
        }

        private void TimerTick()
        {
            try
            {
                if (!paused && !exiting && !IsDaemonRunning() && (DateTime.Now - lastStart).TotalSeconds >= 15)
                {
                    Log("Monitor not detected; restarting it.");
                    StartDaemon();
                }
                if (!exiting && autoScanEnabled && !scanWorker.IsBusy && DateTime.Now >= nextAutoScanAt)
                {
                    nextAutoScanAt = DateTime.Now.AddMinutes(autoScanIntervalMinutes);
                    StartGameScan(false);
                }
                UpdateStatus();
            }
            catch (Exception ex) { Log("Tray status update failed: " + ex.Message); }
        }

        private void ExitApplication()
        {
            if (scanWorker.IsBusy)
            {
                MessageBox.Show("\u672c\u5730\u6e38\u620f\u5e93\u626b\u63cf\u6b63\u5728\u8fdb\u884c\uff0c\u8bf7\u626b\u63cf\u5b8c\u6210\u540e\u518d\u9000\u51fa\u6258\u76d8\u7a0b\u5e8f\u3002", "YAOSHI Auto Mode", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            if (!ConfirmSafeToStop()) return;
            DialogResult result = MessageBox.Show("\u786e\u5b9a\u9000\u51fa YAOSHI Auto Mode \u5e76\u505c\u6b62\u540e\u53f0\u68c0\u6d4b\u5417\uff1f\u4e0b\u6b21 Windows \u767b\u5f55\u65f6\u4f1a\u81ea\u52a8\u91cd\u65b0\u542f\u52a8\u3002", "YAOSHI Auto Mode", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (result != DialogResult.Yes) return;
            exiting = true;
            timer.Stop();
            StopDaemon();
            notify.Visible = false;
            Log("Tray application exited by user.");
            ExitThread();
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                try { timer.Stop(); timer.Dispose(); } catch { }
                try { scanWorker.Dispose(); } catch { }
                try { notify.Visible = false; notify.Dispose(); } catch { }
                try { menu.Dispose(); } catch { }
                if (ownsMutex) { try { mutex.ReleaseMutex(); } catch { } }
                try { mutex.Dispose(); } catch { }
            }
            base.Dispose(disposing);
        }

        [STAThread]
        public static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            using (TrayApplication app = new TrayApplication())
            {
                if (!app.IsPrimary) return;
                Application.Run(app);
            }
        }
    }
}
