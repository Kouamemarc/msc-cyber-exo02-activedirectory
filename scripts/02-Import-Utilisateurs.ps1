<#
.SYNOPSIS
    Peuple l'annuaire laplateforme.io a partir d'un fichier CSV :
    creation des unites d'organisation, des groupes, des utilisateurs,
    et affectation multi-groupes.

.DESCRIPTION
    Test d'admission MSc Cyber - La Plateforme (campus de Lille)
    Auteur : Marc BOHOUSSOU

    Le script est IDEMPOTENT : il peut etre relance sans creer de doublon
    ni ecraser l'existant. Chaque objet est teste avant creation.

.PARAMETER CsvPath
    Chemin du fichier CSV source.

.PARAMETER InitialPassword
    Mot de passe initial applique a tous les comptes. Impose par l'enonce.

.EXAMPLE
    .\02-Import-Utilisateurs.ps1 -CsvPath C:\lab\utilisateurs.csv
#>

#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory

[CmdletBinding()]
param(
    [string] $CsvPath         = "$PSScriptRoot\..\utilisateurs.csv",

    # L'enonce impose cette valeur. Dans un contexte reel, un mot de passe
    # ne serait jamais ecrit en clair dans un script versionne : il serait
    # passe en SecureString, tire d'un coffre (Azure Key Vault, LAPS), ou
    # genere aleatoirement par compte puis communique hors bande.
    [string] $InitialPassword = 'Azerty_2025!'
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory

# =================================================================
# Fonctions utilitaires
# =================================================================

function ConvertTo-AsciiSlug {
    <#
        Retire les diacritiques d'une chaine et remplace les espaces.
        Necessaire car le samAccountName (identifiant de connexion) doit
        rester en ASCII : "Hebergement" et non "Hébergement", faute de quoi
        les outils en ligne de commande et les clients non-Windows
        rencontrent des problemes d'encodage. Le nom d'affichage, lui,
        conserve l'orthographe exacte du CSV.
    #>
    param(
        [Parameter(Mandatory)][string] $Text,
        [string] $SpaceReplacement = '-'
    )
    $normalized = $Text.Normalize([Text.NormalizationForm]::FormD)
    $sb = [Text.StringBuilder]::new()
    foreach ($c in $normalized.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne
            [Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($c)
        }
    }
    return ($sb.ToString() -replace '\s+', $SpaceReplacement -replace "[']", '')
}

function New-SamAccountName {
    <#
        Construit un identifiant "prenom.nom" en ASCII minuscules.
        Le samAccountName est limite a 20 caracteres par Active Directory
        (heritage de la compatibilite NetBIOS) : au-dela, le prenom est
        tronque pour preserver le nom de famille, plus discriminant.
    #>
    param([string] $Prenom, [string] $Nom)

    $p = (ConvertTo-AsciiSlug -Text $Prenom -SpaceReplacement '').ToLower()
    $n = (ConvertTo-AsciiSlug -Text $Nom    -SpaceReplacement '').ToLower()

    $sam = "$p.$n"
    if ($sam.Length -gt 20) {
        $keep = 20 - $n.Length - 1
        if ($keep -lt 1) { $keep = 1 }
        $sam = "$($p.Substring(0, [Math]::Min($keep, $p.Length))).$n"
    }
    return $sam
}

# =================================================================
# Contexte du domaine
# =================================================================

$domain     = Get-ADDomain
$domainDN   = $domain.DistinguishedName          # DC=laplateforme,DC=io
$dnsRoot    = $domain.DNSRoot                    # laplateforme.io

$ouRacine   = "OU=LaPlateforme,$domainDN"
$ouUsers    = "OU=Utilisateurs,$ouRacine"
$ouGroups   = "OU=Groupes,$ouRacine"

Write-Host "=== Domaine cible : $dnsRoot ($domainDN) ===`n" -ForegroundColor Cyan

# =================================================================
# 1. Unites d'organisation
# =================================================================
# Les objets ne sont volontairement PAS crees dans le conteneur par defaut
# CN=Users : celui-ci n'est pas une OU et ne peut donc pas recevoir de
# strategie de groupe (GPO). Une arborescence d'OU dediee permet de
# deleguer l'administration et d'appliquer des GPO ciblees.

Write-Host "--- Unites d'organisation ---" -ForegroundColor Yellow

$ouDefinitions = @(
    @{ Name = 'LaPlateforme'; Path = $domainDN  },
    @{ Name = 'Utilisateurs'; Path = $ouRacine  },
    @{ Name = 'Groupes';      Path = $ouRacine  }
)

foreach ($ou in $ouDefinitions) {
    $dn = "OU=$($ou.Name),$($ou.Path)"
    if (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$dn'" -ErrorAction SilentlyContinue) {
        Write-Host ("  [=] {0} existe deja" -f $ou.Name)
    }
    else {
        New-ADOrganizationalUnit -Name $ou.Name -Path $ou.Path `
            -ProtectedFromAccidentalDeletion $true
        Write-Host ("  [+] {0} creee" -f $ou.Name) -ForegroundColor Green
    }
}

# =================================================================
# 2. Lecture du CSV
# =================================================================

if (-not (Test-Path $CsvPath)) { throw "Fichier introuvable : $CsvPath" }

# -Encoding UTF8 est indispensable : sans lui, PowerShell lit le fichier
# dans la page de codes ANSI de la machine et les accents deviennent des
# caracteres parasites ("Médical").
$utilisateurs = Import-Csv -Path $CsvPath -Delimiter ',' -Encoding UTF8

Write-Host ("`n--- CSV : {0} enregistrements lus ---" -f $utilisateurs.Count) -ForegroundColor Yellow

# =================================================================
# 3. Groupes
# =================================================================
# Un utilisateur pouvant appartenir a plusieurs groupes, le CSV etale les
# appartenances sur six colonnes dont la plupart sont vides. On collecte
# donc l'ensemble des valeurs non vides de groupe1 a groupe6, puis on
# deduplique : c'est cette liste qui donne les groupes a creer.

$colonnesGroupes = 1..6 | ForEach-Object { "groupe$_" }

$groupesUniques = $utilisateurs |
    ForEach-Object { $u = $_; $colonnesGroupes | ForEach-Object { $u.$_ } } |
    Where-Object   { -not [string]::IsNullOrWhiteSpace($_) } |
    ForEach-Object { $_.Trim() } |
    Sort-Object -Unique

Write-Host ("`n--- Groupes : {0} valeurs distinctes ---" -f $groupesUniques.Count) -ForegroundColor Yellow

foreach ($g in $groupesUniques) {
    $sam = ConvertTo-AsciiSlug -Text $g          # "Hébergement" -> "Hebergement"

    if (Get-ADGroup -Filter "SamAccountName -eq '$sam'" -ErrorAction SilentlyContinue) {
        Write-Host ("  [=] {0,-22} existe deja" -f $g)
    }
    else {
        # GroupScope Global + GroupCategory Security : le choix standard
        # pour des groupes de securite internes a un domaine unique.
        New-ADGroup -Name            $g `
                    -SamAccountName  $sam `
                    -GroupScope      Global `
                    -GroupCategory   Security `
                    -Path            $ouGroups `
                    -Description     "Groupe metier importe depuis le CSV"
        Write-Host ("  [+] {0,-22} cree (sam: {1})" -f $g, $sam) -ForegroundColor Green
    }
}

# =================================================================
# 4. Utilisateurs
# =================================================================

$securePwd = ConvertTo-SecureString -String $InitialPassword -AsPlainText -Force
$rapport   = [System.Collections.Generic.List[object]]::new()

Write-Host "`n--- Utilisateurs ---" -ForegroundColor Yellow

foreach ($u in $utilisateurs) {

    $nom    = $u.nom.Trim()
    $prenom = $u.prenom.Trim()
    if ([string]::IsNullOrWhiteSpace($nom)) { continue }

    $sam  = New-SamAccountName -Prenom $prenom -Nom $nom
    $upn  = "$sam@$dnsRoot"

    # Le CSV est en majuscules ; on remet une casse lisible pour l'affichage
    $ti     = (Get-Culture).TextInfo
    $nomAff = $ti.ToTitleCase($nom.ToLower())
    $preAff = $ti.ToTitleCase($prenom.ToLower())

    $existant = Get-ADUser -Filter "SamAccountName -eq '$sam'" -ErrorAction SilentlyContinue

    if ($existant) {
        Write-Host ("  [=] {0,-22} existe deja" -f $sam)
    }
    else {
        New-ADUser `
            -Name                  "$preAff $nomAff" `
            -DisplayName           "$preAff $nomAff" `
            -GivenName             $preAff `
            -Surname               $nomAff `
            -SamAccountName        $sam `
            -UserPrincipalName     $upn `
            -Path                  $ouUsers `
            -AccountPassword       $securePwd `
            -Enabled               $true `
            -ChangePasswordAtLogon $true `
            -PasswordNeverExpires  $false `
            -CannotChangePassword  $false
        Write-Host ("  [+] {0,-22} cree" -f $sam) -ForegroundColor Green
    }

    # ---- Affectation multi-groupes -------------------------------
    $sesGroupes = $colonnesGroupes |
        ForEach-Object { $u.$_ } |
        Where-Object   { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { $_.Trim() }

    foreach ($g in $sesGroupes) {
        $gSam = ConvertTo-AsciiSlug -Text $g

        # Add-ADGroupMember echoue si le membre est deja present : on teste
        # l'appartenance au prealable pour garder le script rejouable.
        $membres = Get-ADGroupMember -Identity $gSam -ErrorAction SilentlyContinue |
                   Select-Object -ExpandProperty SamAccountName

        if ($membres -contains $sam) {
            Write-Host ("      [=] deja membre de {0}" -f $g) -ForegroundColor DarkGray
        }
        else {
            Add-ADGroupMember -Identity $gSam -Members $sam
            Write-Host ("      [+] ajoute a {0}" -f $g) -ForegroundColor DarkGreen
        }
    }

    $rapport.Add([pscustomobject]@{
        Identifiant = $sam
        Nom         = "$preAff $nomAff"
        NbGroupes   = $sesGroupes.Count
        Groupes     = ($sesGroupes -join ', ')
    })
}

# =================================================================
# 5. Synthese
# =================================================================

Write-Host "`n============ SYNTHESE ============" -ForegroundColor Cyan
$rapport | Format-Table -AutoSize

Write-Host ("Utilisateurs traites : {0}" -f $rapport.Count)
Write-Host ("Groupes traites      : {0}" -f $groupesUniques.Count)
Write-Host ("Multi-groupes        : {0} utilisateur(s) dans plus d'un groupe" -f
            ($rapport | Where-Object { $_.NbGroupes -gt 1 }).Count)
Write-Host "`nMot de passe initial : $InitialPassword"
Write-Host "Changement force a la premiere connexion : OUI" -ForegroundColor Yellow
