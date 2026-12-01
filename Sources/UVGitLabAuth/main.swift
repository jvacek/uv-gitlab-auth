import App

// launchd starts the same executable with --renew once a day; opened by a person, it's the setup window.
if CommandLine.arguments.contains("--renew") {
    BackgroundRun.start()
} else {
    SetupApp.main()
}
