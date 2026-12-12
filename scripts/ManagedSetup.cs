using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Windows.Forms;
using Microsoft.Win32;

// Both executables use a compile-time allowlist, including the independent shortcut icon.
// The registry keys, filenames and arguments match windows-installer.nsi and windows-update.ps1.
partial class Setup {
    static readonly string Self = Assembly.GetExecutingAssembly().Location;
    static readonly string Caption = "HowDoI " + Version.Split('+')[0];
    static bool Same(string a, string b) { return String.Equals(a, b, StringComparison.OrdinalIgnoreCase); }
    static string Installed() {
        using (var key = Registry.CurrentUser.OpenSubKey(InstallKey))
            return key == null ? null : key.GetValue("InstallDir") as string;
    }

    static string Validate(string root) {
        if (String.IsNullOrWhiteSpace(root) || !Path.IsPathRooted(root) || root.StartsWith(@"\\"))
            throw new IOException("请选择本机的安装目录。");
        root = Path.GetFullPath(root);
        if (Same(root, Path.GetPathRoot(root))) throw new IOException("不能安装到磁盘根目录。");
        root = root.TrimEnd('\\');
        foreach (var name in Files) {
            var full = Path.Combine(root, name);
            if (File.Exists(full) && (File.GetAttributes(full) & FileAttributes.ReparsePoint) != 0)
                throw new IOException("目标文件是链接，已停止操作。");
            for (var dir = new DirectoryInfo(Path.GetDirectoryName(full)); dir != null; dir = dir.Parent) {
                if (dir.Exists && (dir.Attributes & FileAttributes.ReparsePoint) != 0)
                    throw new IOException("目标目录包含链接，已停止操作。");
                if (Same(dir.FullName, root)) break;
            }
        }
        if (Process.GetProcessesByName("howdoi").Length > 0)
            throw new IOException("请先保存行程并关闭 HowDoI。");
        return root;
    }

    static string Shortcut(string folder) { return Path.Combine(folder, "HowDoI.lnk"); }
    static dynamic Link(string path) {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        return shell.CreateShortcut(path);
    }

#if UNINSTALL
    static void Uninstall(string root) {
        if (!Same(root, Installed())) throw new IOException("安装目录已变化，请从当前安装目录卸载。");
        foreach (string folder in new [] { Desktop, Menu }) {
            string path = Shortcut(folder);
            if (File.Exists(path) && Same(Link(path).TargetPath, Path.Combine(root, "howdoi.exe")))
                File.Delete(path);
        }
        foreach (var file in Files) File.Delete(Path.Combine(root, file));
        foreach (var file in Files) {
            string dir = Path.GetDirectoryName(Path.Combine(root, file));
            while (!Same(dir, root) && Directory.Exists(dir) && !Directory.EnumerateFileSystemEntries(dir).Any()) {
                Directory.Delete(dir);
                dir = Path.GetDirectoryName(dir);
            }
        }
        Registry.CurrentUser.DeleteSubKey(UninstallKey, false);
        Registry.CurrentUser.DeleteSubKey(InstallKey, false);
        if (Directory.Exists(root) && !Directory.EnumerateFileSystemEntries(root).Any())
            Directory.Delete(root);
    }
#else
    static string Choose(string root, out bool desktop) {
        using (var dialog = new Form {
            Text = Caption + " 安装", StartPosition = FormStartPosition.CenterScreen,
            ClientSize = new Size(500,232), MaximizeBox = false, MinimizeBox = false,
            FormBorderStyle = FormBorderStyle.FixedDialog, Font = new Font("Microsoft YaHei UI",10),
            Icon = Icon.ExtractAssociatedIcon(Self), AutoScaleMode = AutoScaleMode.Dpi
        }) {
            var location = new TextBox { Text = root, Left = 22, Top = 74, Width = 360 };
            var browse = new Button { Text = "浏览…", Left = 394, Top = 71, Width = 84, Height = 31 };
            browse.Click += delegate {
                using (var picker = new FolderBrowserDialog {SelectedPath = location.Text, Description = "选择 HowDoI 安装目录"}) {
                    if (picker.ShowDialog(dialog) == DialogResult.OK) location.Text = picker.SelectedPath;
                }
            };
            var option = new CheckBox { Text = "创建桌面快捷方式", Checked = true, AutoSize = true, Left = 22, Top = 117 };
            var install = new Button { Text = "安装", DialogResult = DialogResult.OK, Left = 274, Top = 172, Width = 98, Height = 38 };
            var cancel = new Button { Text = "取消", DialogResult = DialogResult.Cancel, Left = 380, Top = 172, Width = 98, Height = 38 };
            dialog.Controls.AddRange(new Control[] {
                new Label {Text = "安装 " + Caption, Left = 22, Top = 14, AutoSize = true, Font = new Font(dialog.Font.FontFamily,14,FontStyle.Bold)},
                new Label {Text = "安装到当前用户目录，保留已有旅行数据。", Left = 22, Top = 47, AutoSize = true},
                location, browse, option, install, cancel
            });
            dialog.AcceptButton = install;
            dialog.CancelButton = cancel;
            bool confirmed = dialog.ShowDialog() == DialogResult.OK;
            desktop = option.Checked;
            return confirmed ? location.Text : null;
        }
    }

    static void Install(string root, bool desktop) {
        string exe = Path.Combine(root, "howdoi.exe");
        if (!File.Exists(exe) && Files.Any(n => File.Exists(Path.Combine(root,n))))
            throw new IOException("目录包含同名文件，请选择新的空目录。");
        if (File.Exists(exe) && !Same(FileVersionInfo.GetVersionInfo(exe).ProductName, "HowDoI"))
            throw new IOException("此目录已包含其他程序。");
        var undo = new Stack<Action>();
        try {
            using (var zip = new ZipArchive(Assembly.GetExecutingAssembly().GetManifestResourceStream("payload"))) {
                foreach (var name in Files) {
                    string path = Path.Combine(root, name);
                    Directory.CreateDirectory(Path.GetDirectoryName(path));
                    Preserve(undo, path);
                    zip.GetEntry(name).ExtractToFile(path,true);
                }
            }
            if (!Same(FileVersionInfo.GetVersionInfo(exe).ProductVersion, Version))
                throw new IOException("程序版本不匹配。");
            foreach (string folder in desktop ? new [] {Menu,Desktop} : new [] {Menu}) {
                Directory.CreateDirectory(folder);
                var path = Shortcut(folder);
                Preserve(undo, path);
                dynamic link = Link(path);
                link.TargetPath = exe;
                link.WorkingDirectory = root;
                link.Arguments = "";
                link.IconLocation = Path.Combine(root,IconFile) + ",0";
                link.Save();
                if (!Same(Link(path).TargetPath,exe)) throw new IOException("快捷方式创建失败。");
            }
            string uninstaller = "\"" + Path.Combine(root,"Uninstall.exe") + "\"";
            WriteKey(undo, InstallKey, new Dictionary<string,object> {{"InstallDir",root}});
            WriteKey(undo, UninstallKey, new Dictionary<string,object> {
                {"DisplayName","HowDoI"}, {"DisplayVersion",Version}, {"DisplayIcon",exe},
                {"Publisher","K1TAproject"}, {"InstallLocation",root}, {"NoModify",1}, {"NoRepair",1},
                {"UninstallString",uninstaller}, {"QuietUninstallString",uninstaller + " /S"}
            });
        } catch {
            foreach (Action restore in undo) {
                try { restore(); } catch (Exception ex) { Console.Error.WriteLine(ex.Message); }
            }
            throw;
        }
    }

    static void Preserve(Stack<Action> undo, string path) {
        byte[] previous = File.Exists(path) ? File.ReadAllBytes(path) : null;
        undo.Push(delegate { if (previous == null) File.Delete(path); else File.WriteAllBytes(path,previous); });
    }

    static void WriteKey(Stack<Action> undo, string path, Dictionary<string,object> values) {
        using (var old = Registry.CurrentUser.OpenSubKey(path))
            if (old == null) undo.Push(delegate { Registry.CurrentUser.DeleteSubKey(path,false); });
        using (var key = Registry.CurrentUser.CreateSubKey(path)) {
            foreach (var pair in values) {
                string name = pair.Key;
                object previous = key.GetValue(name);
                undo.Push(delegate {
                    using (var k = Registry.CurrentUser.OpenSubKey(path,true)) {
                        if (previous == null) k.DeleteValue(name,false); else k.SetValue(name,previous);
                    }
                });
                key.SetValue(name,pair.Value);
            }
        }
    }
#endif

    [STAThread]
    static int Main(string[] args) {
        bool silent = args.Any(a => Same(a,"/S"));
        try {
            Application.EnableVisualStyles();
#if UNINSTALL
            string root = Validate(Installed());
            if (args.Length == 2 && Same(args[0],"/finish")) {
                try {
                    using (var parent = Process.GetProcessById(int.Parse(args[1]))) {
                        if (!parent.WaitForExit(10000)) throw new IOException("卸载超时。");
                    }
                } catch (ArgumentException) { /* Parent already exited. */ }
                Uninstall(root);
                return 0;
            }
            if (!Same(Path.GetDirectoryName(Self),root)) throw new IOException("请从原安装目录卸载。");
            if (!silent && MessageBox.Show("卸载 HowDoI 并保留旅行数据？", Caption, MessageBoxButtons.OKCancel) != DialogResult.OK) return 1;
            // Run the removal from the user's temporary folder so the installed EXE is unlocked.
            string helper = Path.Combine(Path.GetTempPath(),"HowDoI-Uninstall-" + Guid.NewGuid().ToString("N") + ".exe");
            File.Copy(Self,helper);
            Process.Start(new ProcessStartInfo(helper, "/finish " + Process.GetCurrentProcess().Id) {
                UseShellExecute = false, WorkingDirectory = Path.GetTempPath()
            });
#else
            string root = Installed() ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Programs","HowDoI");
            int target = Array.FindIndex(args, a => a.StartsWith("/D=",StringComparison.OrdinalIgnoreCase));
            if (target >= 0) root = String.Join(" ",args.Skip(target)).Substring(3);
            bool desktop = true;
            if (!silent) root = Choose(root,out desktop);
            if (root == null) return 1;
            Install(Validate(root),desktop);
            if (!silent) MessageBox.Show("安装完成。可从开始菜单打开 HowDoI。",Caption);
#endif
            return 0;
        } catch (Exception error) {
            if (silent) Console.Error.WriteLine(error);
            else MessageBox.Show(error.Message,Caption,MessageBoxButtons.OK,MessageBoxIcon.Error);
            return 2;
        }
    }
}
