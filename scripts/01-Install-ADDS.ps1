<#
.SYNOPSIS
    Installe le role AD DS et promeut le serveur en controleur de domaine
    pour la nouvelle foret "laplateforme.io".

.DESCRIPTION
    Test d'admission MSc Cyber - La Plateforme (campus de Lille)
    Auteur : Marc BOHOUSSOU

    A executer en PowerShell ELEVE (Executer en tant qu'administrateur).
    Le serveur redemarre automatiquement a la fin de la promotion.

.NOTES
    Environnement : Windows Server 2025 Datacenter, VM Azure.
#>

#Requires -RunAsAdministrator

$ErrorActionPreference = 'Stop'

$DomainName    = 'laplateforme.io'
$NetbiosName   = 'LAPLATEFORME'
$ForestMode    = 'WinThreshold'   # niveau fonctionnel 2016, valeur la plus haute
                                  # acceptee par Install-ADDSForest

Write-Host "=== Etape 1 : verification de la configuration reseau ===" -ForegroundColor Cyan

# Un controleur de domaine doit avoir une adresse IP stable : il est le
# serveur DNS de reference du domaine, et les clients le joignent par son
# adresse. Sur une VM Azure, l'adresse privee est distribuee par DHCP mais
# reste reservee a la carte pour toute la duree de vie de la VM : elle est
# donc stable de fait. Azure recommande de conserver ce DHCP plutot que de
# figer l'adresse dans l'OS, ce qui desynchroniserait la VM du plan de
# controle Azure. L'avertissement emis par Install-ADDSForest a ce sujet
# est donc attendu et sans consequence ici.

$nic = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway }
Write-Host ("  Interface       : {0}" -f $nic.InterfaceAlias)
Write-Host ("  Adresse IPv4    : {0}" -f $nic.IPv4Address.IPAddress)
Write-Host ("  Passerelle      : {0}" -f $nic.IPv4DefaultGateway.NextHop)
Write-Host ("  Serveurs DNS    : {0}" -f ($nic.DNSServer.ServerAddresses -join ', '))

Write-Host "`n=== Etape 2 : installation du role AD DS ===" -ForegroundColor Cyan

# -IncludeManagementTools installe aussi le module PowerShell ActiveDirectory
# et la console "Utilisateurs et ordinateurs Active Directory", necessaires
# a la suite du travail.
$feature = Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools
Write-Host ("  Resultat        : {0}" -f $feature.ExitCode)
Write-Host ("  Redemarrage requis : {0}" -f $feature.RestartNeeded)

Import-Module ADDSDeployment

Write-Host "`n=== Etape 3 : promotion en controleur de domaine ===" -ForegroundColor Cyan
Write-Host "  Foret          : $DomainName"
Write-Host "  NetBIOS        : $NetbiosName"
Write-Host "  Le serveur va redemarrer automatiquement.`n" -ForegroundColor Yellow

# Le mot de passe DSRM (Directory Services Restore Mode) est celui du compte
# de restauration hors ligne de l'annuaire. Il est distinct du mot de passe
# administrateur du domaine et doit etre conserve en lieu sur : sans lui,
# aucune restauration autoritaire de l'annuaire n'est possible.
$dsrmPassword = Read-Host -Prompt 'Mot de passe DSRM (mode restauration)' -AsSecureString

Install-ADDSForest `
    -DomainName                    $DomainName `
    -DomainNetbiosName             $NetbiosName `
    -ForestMode                    $ForestMode `
    -DomainMode                    $ForestMode `
    -InstallDns:$true `
    -DatabasePath                  'C:\Windows\NTDS' `
    -LogPath                       'C:\Windows\NTDS' `
    -SysvolPath                    'C:\Windows\SYSVOL' `
    -SafeModeAdministratorPassword $dsrmPassword `
    -CreateDnsDelegation:$false `
    -NoRebootOnCompletion:$false `
    -Force:$true
