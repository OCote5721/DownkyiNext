using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Microsoft.UI.Xaml;

namespace DownKyi.Windows;

public partial class App : Application
{
    private MainWindow? window;
    private Mutex? instance;
    private EventWaitHandle? show;
    private RegisteredWaitHandle? registered;

    public App()
    {
        UnhandledException += (_, args) => RecordStartupFailure(args.Exception);
        try { InitializeComponent(); }
        catch (Exception error) { RecordStartupFailure(error); throw; }
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        string profile = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(LocalProfile.ProfileRoot().ToUpperInvariant())))[..16];
        string instanceName = @"Local\DownKyi.Windows." + profile;
        instance = new Mutex(true, instanceName, out bool firstInstance);
        show = new EventWaitHandle(false, EventResetMode.AutoReset, instanceName + ".Show");
        if (!firstInstance)
        {
            show.Set();
            show.Dispose();
            instance.Dispose();
            Exit();
            return;
        }

        try { window = new MainWindow(); }
        catch (Exception error) { RecordStartupFailure(error); throw; }
        var dispatcher = window.DispatcherQueue;
        registered = ThreadPool.RegisterWaitForSingleObject(show, (_, _) => dispatcher.TryEnqueue(window.ShowMain),
            null, Timeout.Infinite, executeOnlyOnce: false);
        window.Closed += (_, _) =>
        {
            registered.Unregister(null);
            show.Dispose();
            instance.ReleaseMutex();
            instance.Dispose();
        };
        window.ShowMain();
    }

    private static void RecordStartupFailure(Exception? error)
    {
        if (error is null)
            return;
        try
        {
            string directory = LocalProfile.ProfileRoot();
            Directory.CreateDirectory(directory);
            File.WriteAllText(Path.Combine(directory, "application-error.log"), error.ToString());
        }
        catch (Exception) { }
    }
}
