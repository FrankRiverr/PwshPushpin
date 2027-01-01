@{
    Platforms = @(
        @{ Name = 'Legacy'; MinimumBuild = 0; Target = 'winexe' }
        @{ Name = 'Detached'; MinimumBuild = 26100; Target = 'exe' }
    )

    # An MSI-only update can keep prewarm clients bound to this exact launcher set.
    Release = @{
        Version = '1.1.0'
        CompatibleModules = @('1.1.0', '1.1.1')
        Controller = '1BF738507D82C6C1E18846DFFD6E5AA4BF8424C3D8C7772048C293FE75C27A90'
        Runtime = '75CFCE93DD1C490CDED595579BDFF9711E63DF96A7956EA0CF8F5259D8264835'
        Catalog = 'E3185DA03098B23FDBAB6EF33DD1829BADB1D07C8890C9F93D3B5A8D8C63A340'
    }

    # Ordered after the original release in Runtime.lock.psd1. Servicing builds can share a set.
    PublishedSets = @(
        @{
            'Legacy-User.bin' = '821923F232DD15B2153CF33F1D3020AEA459DFDA5CFF3EF6FB90A7BD3C85D7EB'
            'Legacy-Admin.bin' = '33C7DEE3AA2C77182E6B1BE5D067BDFF1410F6EE71D79B9717C4F5AB528D5D77'
            'Legacy-Shared-Prewarm.bin' = '88EB51F9B9790DB086F46F7C33321190424184067BAFCDCCAF1D007AD7E9E9FE'
            'Legacy-Prewarm.bin' = 'AC1C064DD160B5DD1E8E0ACCB403D6FE9487473DD51A4086ADC01D8219898632'
            'Detached-User.bin' = 'B25640F12DA2AA886DEEE0FAF170C738E0FDD800667321E513D6B351CC323E14'
            'Detached-Admin.bin' = '5FC4D9093DBDDB1C56344B3BAEBB9CD8010FF3A9BB72BAD7AE57CBF24AAD2E04'
            'Detached-Shared-Prewarm.bin' = '46444DE28F91CC312429CEA7FD5C49AD993834D90AE8E0A53A3A9C8A14B8BF24'
            'Detached-Prewarm.bin' = 'C31E052125A57B8C8852AC0549BE172F4DFB62DFF45F6469639B3B743E1A20F6'
        }
    )

    Roles = @{
        User           = 'User'
        Admin          = 'Admin'
        SharedLayer    = 'Shared-Prewarm'
        PublishedLayer = 'Prewarm'
    }
}
