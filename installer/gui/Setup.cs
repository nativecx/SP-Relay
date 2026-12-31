using System;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Markup;
using System.Windows.Media.Imaging;
using Microsoft.Win32;

[assembly: AssemblyTitle("SP Relay Setup")]
[assembly: AssemblyProduct("SP Relay")]
[assembly: AssemblyVersion("1.0.1.0")]
[assembly: AssemblyDescription("Unofficial installer for Standard Procedures 1.0.10")]

namespace SPSetup
{
    public sealed class Setup
    {
        enum Page { Select, Review, Running, Done, Error }
        Page page;
        bool ru = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "ru";
        bool restore, download;
        string game, tool = "";
        string details = "";
        readonly Window window;
        readonly Button primary, secondary;

        [STAThread]
        static void Main()
        {
            try
            {
                var app = new Application();
                app.Run(new Setup(SteamLocator.FindGame()).Window);
            }
            catch (Exception e) { MessageBox.Show(e.Message, "SP Relay", MessageBoxButton.OK, MessageBoxImage.Error); }
        }

        public Window Window { get { return window; } }
        T Get<T>(string name) where T : class { return (T)window.FindName(name); }
        string T(string en, string russian) { return ru ? russian : en; }
        void Text(string name, string value) { Get<TextBlock>(name).Text = value; }
        void Show(string name, bool visible) { Get<UIElement>(name).Visibility = visible ? Visibility.Visible : Visibility.Collapsed; }
        void DescribeButton(string name, string description)
        {
            var button = Get<Button>(name);
            AutomationProperties.SetName(button, description);
            button.ToolTip = description;
        }

        public Setup(string folder)
        {
            game = folder;
            using (var stream = Package.Resource("Setup.xaml")) window = (Window)XamlReader.Load(stream);
            var area = SystemParameters.WorkArea;
            var scale = Math.Min(1, Math.Min(area.Width / window.Width, area.Height / window.Height));
            window.Width *= scale;
            window.Height *= scale;
            using (var stream = Package.Resource("Setup.ico"))
                Get<Image>("TitleIcon").Source = window.Icon = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
            primary = Get<Button>("Primary");
            secondary = Get<Button>("Secondary");
            Get<DockPanel>("TitleBar").MouseLeftButtonDown += delegate { window.DragMove(); };
            Get<Button>("Exit").Click += delegate { window.Close(); };
            Get<Button>("Minimize").Click += delegate { window.WindowState = WindowState.Minimized; };
            window.Closing += (sender, args) => { args.Cancel = page == Page.Running; };
            Get<Button>("Lang").Click += delegate { ru = !ru; Refresh(); };
            Get<Button>("GameBrowse").Click += delegate { Browse(true); };
            Get<Button>("ToolBrowse").Click += delegate { Browse(false); };
            Get<Button>("Reset").Click += delegate { tool = ""; Refresh(); };
            secondary.Click += delegate {
                if (page == Page.Select) { restore = true; page = Page.Review; }
                else page = Page.Select;
                Refresh();
            };
            primary.Click += delegate {
                if (page == Page.Select) { restore = false; page = Page.Review; Refresh(); }
                else if (page == Page.Review) Start();
                else if (page == Page.Done) window.Close();
                else if (page == Page.Error) { page = Page.Select; Refresh(); }
            };
            Refresh();
        }

        void Browse(bool selectGame)
        {
            string name = selectGame ? "Standard_Procedures.exe" : "gdre_tools.exe";
            var dialog = new OpenFileDialog {
                Title = T("Select ", "Выберите ") + name, Filter = name + "|" + name,
                FileName = name, CheckFileExists = true, Multiselect = false
            };
            if (selectGame && Directory.Exists(game)) dialog.InitialDirectory = game;
            if (dialog.ShowDialog(window) != true) return;
            if (!String.Equals(Path.GetFileName(dialog.FileName), name, StringComparison.OrdinalIgnoreCase))
            {
                MessageBox.Show(window, dialog.Title, window.Title);
                return;
            }
            if (selectGame) game = Path.GetDirectoryName(dialog.FileName);
            else tool = dialog.FileName;
            Refresh();
        }

        void Refresh()
        {
            bool choose = page == Page.Select, busy = page == Page.Running;
            bool valid = SteamLocator.IsGame(game);
            string pck = Path.Combine(game, "Standard_Procedures.pck");
            bool backup = File.Exists(pck + ".vanilla"), record = File.Exists(pck + ".sp-loader.json");
            if (choose) download = tool == "" && !Package.Cached;
            Text("LanguageLabel", ru ? "EN" : "RU");
            DescribeButton("Lang", T("Switch to Russian", "Переключить на английский"));
            DescribeButton("GameBrowse", T("Browse for the game executable", "Выбрать файл игры"));
            DescribeButton("ToolBrowse", T("Browse for GDRE Tools", "Выбрать GDRE Tools"));
            Text("Caption", T("SP Relay 1.0.1 Setup", "Установка SP Relay 1.0.1"));
            Text("Subtitle", T("For Standard Procedures 1.0.10", "Для Standard Procedures 1.0.10"));
            Show("Choices", choose);
            Show("Review", !choose);
            Show("Details", (page == Page.Error || page == Page.Done) && details != "");
            Get<TextBox>("Details").Text = details;
            Show("Progress", busy);
            Get<Button>("Lang").IsEnabled = !busy;
            Get<Button>("Exit").IsEnabled = !busy;
            primary.IsEnabled = !busy;
            secondary.IsEnabled = !busy;
            Show("Secondary", page != Page.Error && !busy);
            secondary.Content = T("Back", "Назад");
            string install = T("Install", "Установить");
            if (choose)
            {
                Text("GameLabel", T("Game folder", "Папка игры"));
                Text("Detected", valid ? T("✓ Files found", "✓ Файлы найдены") : "");
                Text("GamePath", game == "" ? T("Select Standard_Procedures.exe", "Выберите Standard_Procedures.exe") : game);
                Get<TextBlock>("GamePath").ToolTip = game;
                Text("ToolPath", tool != "" ? tool : download ? T("Download 2.7.4 (41 MB)", "Скачать 2.7.4 (41 МБ)")
                    : T("Use cached 2.7.4", "Версия 2.7.4 из кэша"));
                Get<TextBlock>("ToolPath").ToolTip = tool == "" ? T("Or select a local gdre_tools.exe", "Или выберите локальный gdre_tools.exe") : tool;
                Show("Reset", tool != "");
                Get<Button>("Reset").Content = T("Use default", "По умолчанию");
                secondary.Content = T("Restore game", "Восстановить игру");
                secondary.IsEnabled = valid && backup && record;
                primary.IsEnabled = valid && backup == record;
                Text("ActionLabel", install);
                Text("Status", !valid ? T("Choose the game executable beside Standard_Procedures.pck.", "Выберите файл игры рядом с Standard_Procedures.pck.") :
                    backup != record ? T("Backup or install record missing. Keep the remaining file and check the README.", "Не хватает копии или файла контрольных сумм. Сохраните оставшийся файл и проверьте README.") :
                    record ? T("Updated to 1.0.10? Choose Install to keep the 1.0.9 backup and create a new one.", "Обновили игру до 1.0.10? Нажмите «Установить», чтобы сохранить копию 1.0.9 и создать новую.") :
                    T("Setup makes a verified backup so you can restore the game.", "Установщик создаст и проверит резервную копию игры."));
                return;
            }
            Text("Target", game);
            Get<TextBlock>("Target").ToolTip = game;
            if (page == Page.Done)
            {
                Text("ReviewTitle", restore ? T("ORIGINAL GAME RESTORED", "ИГРА ВОССТАНОВЛЕНА") : T("SP RELAY INSTALLED", "SP RELAY УСТАНОВЛЕН"));
                Text("Summary", restore ? T("The original PCK matches your backup. Start the game normally.", "Контрольная сумма PCK совпадает с оригиналом. Запустите игру как обычно.") :
                    T("Launch the game through Steam. Press F9 for mod settings or F10 for third-person view.", "Запустите игру через Steam. Нажмите F9 для настроек или F10 для вида от третьего лица."));
                Text("ActionLabel", T("Finish", "Готово"));
                Text("Status", T("Keep the .vanilla backup and .sp-loader.json record together.", "Сохраните файлы .vanilla и .sp-loader.json вместе."));
            }
            else if (page == Page.Error)
            {
                Text("ReviewTitle", T("SETUP STOPPED", "ОПЕРАЦИЯ ПРЕРВАНА"));
                Text("Summary", T("Check the selected folder, available disk space and GDRE Tools. Close the game before retrying.", "Проверьте путь к игре, место на диске и GDRE Tools. Закройте игру перед повторной попыткой."));
                Text("Status", T("Keep any existing backup and install record.", "Сохраните резервную копию и файл контрольных сумм."));
                Text("ActionLabel", T("Back to setup", "К установке"));
            }
            else
            {
                Text("ReviewTitle", restore ? T("RESTORE ORIGINAL GAME", "ВОССТАНОВЛЕНИЕ ИГРЫ") : T("INSTALL SP RELAY", "УСТАНОВКА SP RELAY"));
                Text("Summary", restore ? T("Restore the verified backup offline. If the PCK differs from the install record, Setup stops. Saves and external mods stay in place.", "Восстановить игру из проверенной копии без интернета. Если контрольная сумма PCK не совпадёт с записью, операция прервётся. Сохранения и внешние моды останутся на месте.") :
                    (download ? T("Download GDRE Tools 2.7.4 from GitHub (41 MB) and verify its SHA-256. ", "Скачать GDRE Tools 2.7.4 с GitHub (41 МБ) и проверить SHA-256. ") :
                    tool != "" ? T("Run the selected local GDRE Tools. ", "Запустить выбранный файл GDRE Tools. ") : T("Verify cached GDRE Tools. ", "Проверить GDRE Tools из кэша. ")) +
                    T("Back up the original PCK or verify its existing backup, then install API 8 and Local Freedom.", "Создать или проверить копию исходного PCK и установить API 8 и Local Freedom."));
                Text("Status", busy ? T("Preparing files…", "Подготовка файлов…") : T("Close the game before continuing. Keep several GB free on the game drive.", "Закройте игру. Освободите несколько гигабайт на диске с игрой."));
                Text("ActionLabel", busy ? T("Working…", "Выполнение…") : restore ? T("Restore", "Восстановить") : download ? T("Download and install", "Скачать и установить") : install);
            }
        }

        void Report(string stage)
        {
            string label;
            switch (stage)
            {
                case "download": label = T("Downloading GDRE Tools…", "Загрузка GDRE Tools…"); break;
                case "checksum": label = T("Checking GDRE Tools…", "Проверка GDRE Tools…"); break;
                case "check": label = T("Checking game files…", "Проверка файлов игры…"); break;
                case "version": label = T("Checking game version…", "Проверка версии игры…"); break;
                case "patch": label = T("Building the modded package…", "Сборка пакета с модами…"); break;
                case "verify": label = T("Verifying installed scripts…", "Проверка скриптов…"); break;
                case "backup": label = T("Verifying backup…", "Проверка резервной копии…"); break;
                case "apply": label = T("Applying changes…", "Применение изменений…"); break;
                case "restore": label = T("Restoring original game…", "Восстановление игры…"); break;
                default: return;
            }
            Text("Status", label);
        }

        async void Start()
        {
            page = Page.Running;
            Refresh();
            Get<ProgressBar>("Progress").IsIndeterminate = true;
            try
            {
                details = await Task.Run(() => Package.Run(game, tool, restore, download,
                    stage => window.Dispatcher.Invoke(() => Report(stage))));
                page = Page.Done;
            }
            catch (Exception e)
            {
                page = Page.Error;
                details = e.Message;
            }
            Refresh();
        }
    }
}
