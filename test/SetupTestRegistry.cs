// Compiled only in the isolated installer fixture. No reads/writes to the user's registry.
using System;
using System.IO;

partial class Setup {
    static class Registry {
        public static readonly TestKey CurrentUser = new TestKey(Path.Combine(Path.GetDirectoryName(Desktop), "registry"));
    }
    class TestKey : IDisposable {
        readonly string root;
        public TestKey(string path) { root = path; }
        public TestKey OpenSubKey(string name, bool writable = false) {
            var path = Path.Combine(root, name);
            return Directory.Exists(path) ? new TestKey(path) : null;
        }
        public TestKey CreateSubKey(string name) {
            return new TestKey(Directory.CreateDirectory(Path.Combine(root, name)).FullName);
        }
        public void DeleteSubKey(string name, bool required) {
            string dir = Path.Combine(root, name);
            if (!Directory.Exists(dir)) return;
            foreach (string file in Directory.GetFiles(dir)) File.Delete(file);
            Directory.Delete(dir);
        }
        public object GetValue(string name) {
            string path = Path.Combine(root, name);
            return File.Exists(path) ? File.ReadAllText(path) : null;
        }
        public void SetValue(string name, object value) { File.WriteAllText(Path.Combine(root, name), value.ToString()); }
        public void DeleteValue(string name, bool required) { File.Delete(Path.Combine(root, name)); }
        public void Dispose() {}
    }
}
