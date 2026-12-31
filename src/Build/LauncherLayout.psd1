@{
    Platforms = @(
        @{ Name = 'Legacy'; MinimumBuild = 0; Target = 'winexe' }
        @{ Name = 'Detached'; MinimumBuild = 26100; Target = 'exe' }
    )

    Roles = @{
        User           = 'User'
        Admin          = 'Admin'
        SharedLayer    = 'Shared-Prewarm'
        PublishedLayer = 'Prewarm'
    }
}
