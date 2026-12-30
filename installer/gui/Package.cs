using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Reflection;
using System.Security.Cryptography;

namespace SPSetup
{
    internal static class Package
    {
        const string Archive = "GDRE_tools-v2.7.4-windows.zip";
        const string Url = "https://github.com/GDRETools/gdsdecomp/releases/download/v2.7.4/" + Archive;
        const string Digest = "AF24C563EEE501EFFB194D83595DE64696C32547B2246034DBFB891A24BFA0AD";
        static readonly string Cache = Path.Combine(Environment.GetEnvironmentVariable("LOCALAPPDATA") ??
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "SP-ModLoader", Archive);

        internal static bool Cached { get { return File.Exists(Cache); } }

        internal static Stream Resource(string name)
        {
            var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name);
            if (stream == null) throw new InvalidDataException("Missing resource " + name);
            return stream;
        }

        // Check the same open stream that will be extracted. Never run files from the shared cache.
        static void ExtractTools(FileStream stream, string dest)
        {
            using (var sha = SHA256.Create())
                if (BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "") != Digest)
                    throw new InvalidDataException("GDRE Tools SHA-256 mismatch. Remove the cached archive if present and retry.\n" + Cache);
            stream.Position = 0;
            using (var zip = new ZipArchive(stream, ZipArchiveMode.Read, true)) zip.ExtractToDirectory(dest);
        }

        static string GetTools(string work, bool allowDownload, Action<string> report)
        {
            var dir = Path.Combine(work, "tools");
            if (!allowDownload)
            {
                report("checksum");
                using (var file = File.OpenRead(Cache)) ExtractTools(file, dir);
            }
            else
            {
                report("download");
                string temp = Path.Combine(work, Archive);
                ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
                using (var client = new WebClient()) client.DownloadFile(Url, temp);
                report("checksum");
                using (var file = File.OpenRead(temp)) ExtractTools(file, dir);
                try
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(Cache));
                    File.Move(temp, Cache);
                }
                catch (IOException) { } // Caching is optional.
                catch (UnauthorizedAccessException) { }
            }
            return Path.Combine(dir, "gdre_tools.exe");
        }

        static string Quote(string path)
        {
            if (path.Contains("\"") || !Path.IsPathRooted(path)) throw new ArgumentException("Expected an absolute path.");
            return "\"" + Path.GetFullPath(path).TrimEnd('\\', '/') + "\"";
        }

        internal static string Run(string game, string tool, bool restore, bool allowDownload, Action<string> report)
        {
            if (!SteamLocator.IsGame(game)) throw new FileNotFoundException("Select the Standard Procedures game folder.");
            string work = Path.Combine(Path.GetTempPath(), "SP-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(work);
            string warning = "";
            try
            {
                using (var stream = Resource("payload.zip"))
                using (var zip = new ZipArchive(stream)) zip.ExtractToDirectory(work);
                var script = Path.Combine(work, "installer", "Install.ps1");
                var args = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "
                    + Quote(script) + " -ReportStages -GameDir " + Quote(game);
                if (restore) args += " -Restore";
                else
                {
                    if (String.IsNullOrEmpty(tool)) tool = GetTools(work, allowDownload, report);
                    if (!File.Exists(tool) || !String.Equals(Path.GetFileName(tool), "gdre_tools.exe", StringComparison.OrdinalIgnoreCase))
                        throw new FileNotFoundException("Select gdre_tools.exe from a trusted GDRE Tools folder.");
                    args += " -Gdre " + Quote(tool);
                }
                var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory,
                    @"WindowsPowerShell\v1.0\powershell.exe"), args) {
                    UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = work,
                    RedirectStandardOutput = true, RedirectStandardError = true
                };
                // A terminal running PowerShell 7 can pass its own module paths to this app.
                start.EnvironmentVariables.Remove("PSModulePath");
                using (var process = Process.Start(start))
                {
                    var error = process.StandardError.ReadToEndAsync();
                    bool confirmed = false;
                    string line;
                    while ((line = process.StandardOutput.ReadLine()) != null)
                    {
                        if (line.StartsWith("STAGE ")) report(line.Substring(6));
                        if (line.StartsWith(restore ? "Restored." : "Installed API 8.")) confirmed = true;
                        if (line.StartsWith("WARNING:")) warning += line + Environment.NewLine;
                    }
                    process.WaitForExit();
                    if (process.ExitCode != 0 || !confirmed)
                        throw new InvalidOperationException(String.IsNullOrWhiteSpace(error.Result)
                            ? "Installer did not confirm completion. Exit code " + process.ExitCode : error.Result.Trim());
                }
            }
            finally
            {
                try
                {
                    var dir = new DirectoryInfo(work);
                    if (dir.Parent.FullName == new DirectoryInfo(Path.GetTempPath()).FullName.TrimEnd('\\') &&
                        !dir.Attributes.HasFlag(FileAttributes.ReparsePoint)) dir.Delete(true);
                }
                catch (IOException) { warning += "Could not remove " + work; }
                catch (UnauthorizedAccessException) { warning += "Could not remove " + work; }
            }
            return warning;
        }
    }
}
