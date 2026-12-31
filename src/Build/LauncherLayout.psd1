@{
    Platforms = @(
        @{ Name = 'Legacy'; MinimumBuild = 0; Target = 'winexe' }
        @{ Name = 'Detached'; MinimumBuild = 26100; Target = 'exe' }
    )

    # An MSI-only update can keep prewarm clients bound to this exact launcher set.
    Release = @{
        Version = '1.1.0'
        Controller = '1BF738507D82C6C1E18846DFFD6E5AA4BF8424C3D8C7772048C293FE75C27A90'
        Runtime = '75CFCE93DD1C490CDED595579BDFF9711E63DF96A7956EA0CF8F5259D8264835'
        Catalog = 'E3185DA03098B23FDBAB6EF33DD1829BADB1D07C8890C9F93D3B5A8D8C63A340'
    }

    Roles = @{
        User           = 'User'
        Admin          = 'Admin'
        SharedLayer    = 'Shared-Prewarm'
        PublishedLayer = 'Prewarm'
    }
}
