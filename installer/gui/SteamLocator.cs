using System;
using System.Collections.Generic;
using System.IO;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace SPSetup
{
    internal static class SteamLocator
    {
        internal static bool IsGame(string folder)
        {
            return !String.IsNullOrWhiteSpace(folder) &&
                File.Exists(Path.Combine(folder, "Standard_Procedures.exe")) &&
                File.Exists(Path.Combine(folder, "Standard_Procedures.pck"));
        }

        internal static string FindGame()
        {
            var roots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            roots.Add(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "Steam"));
            try
            {
                var steam = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Valve\Steam", "SteamPath", null) as string;
                if (!String.IsNullOrWhiteSpace(steam)) roots.Add(Path.GetFullPath(steam));
            }
            catch (System.Security.SecurityException) { }
            catch (UnauthorizedAccessException) { }
            catch (ArgumentException) { }
            var libraries = new HashSet<string>(roots, StringComparer.OrdinalIgnoreCase);
            foreach (var root in roots)
            {
                try
                {
                    foreach (var line in File.ReadLines(Path.Combine(root, "steamapps", "libraryfolders.vdf")))
                    {
                        var m = Regex.Match(line, @"^\s*""path""\s+""([^""]+)""", RegexOptions.IgnoreCase);
                        if (m.Success) libraries.Add(m.Groups[1].Value.Replace(@"\\", @"\"));
                    }
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
            foreach (string dir in libraries)
            {
                try
                {
                    var game = Path.Combine(dir, "steamapps", "common", "Standard Procedures");
                    if (IsGame(game)) return game;
                }
                catch (ArgumentException) { }
            }
            return "";
        }
    }
}
