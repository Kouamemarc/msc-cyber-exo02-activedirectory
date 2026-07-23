<#
.SYNOPSIS
    Verifications post-import : elles produisent les preuves attendues au
    rendu. A executer apres 02-Import-Utilisateurs.ps1.

.DESCRIPTION
    Test d'admission MSc Cyber - La Plateforme (campus de Lille)
    Auteur : Marc BOHOUSSOU
#>

#Requires -Modules ActiveDirectory
Import-Module ActiveDirectory

$domainDN = (Get-ADDomain).DistinguishedName
$ouUsers  = "OU=Utilisateurs,OU=LaPlateforme,$domainDN"
$ouGroups = "OU=Groupes,OU=LaPlateforme,$domainDN"

# -----------------------------------------------------------------
Write-Host "`n=== 1. Foret et domaine ===" -ForegroundColor Cyan
Get-ADDomain  | Select-Object DNSRoot, NetBIOSName, DomainMode, DistinguishedName
Get-ADForest  | Select-Object Name, ForestMode, @{n='DC';e={$_.DomainControllers}}

# -----------------------------------------------------------------
Write-Host "`n=== 2. Utilisateurs crees ===" -ForegroundColor Cyan
Get-ADUser -SearchBase $ouUsers -Filter * -Properties DisplayName, Enabled |
    Select-Object SamAccountName, DisplayName, Enabled |
    Sort-Object SamAccountName | Format-Table -AutoSize

Write-Host ("Total : {0} utilisateurs" -f
    (Get-ADUser -SearchBase $ouUsers -Filter *).Count)

# -----------------------------------------------------------------
Write-Host "`n=== 3. Groupes et effectifs ===" -ForegroundColor Cyan
Get-ADGroup -SearchBase $ouGroups -Filter * |
    Select-Object Name,
        @{ n = 'Membres'; e = { @(Get-ADGroupMember $_ -ErrorAction SilentlyContinue).Count } } |
    Sort-Object Membres -Descending | Format-Table -AutoSize
# Note : l'operateur @( ) est indispensable. Sans lui, un groupe ne comptant
# qu'un seul membre fait retourner a Get-ADGroupMember un objet unique et non
# un tableau ; .Count sur cet objet ne renvoie rien, et la colonne s'affiche
# vide au lieu d'afficher 1.

# -----------------------------------------------------------------
Write-Host "`n=== 4. Preuve de l'appartenance MULTI-GROUPES ===" -ForegroundColor Cyan
# THILLOT MARC est le cas le plus representatif du CSV : il appartient a
# six groupes, ce qui valide le traitement des colonnes groupe1 a groupe6.
$cible = 'marc.thillot'
Write-Host "Groupes de $cible :"
Get-ADPrincipalGroupMembership -Identity $cible |
    Select-Object Name, GroupScope | Sort-Object Name | Format-Table -AutoSize

Write-Host "`nUtilisateurs appartenant a plus d'un groupe :"
Get-ADUser -SearchBase $ouUsers -Filter * | ForEach-Object {
    $n = (Get-ADPrincipalGroupMembership $_ |
          Where-Object { $_.Name -ne 'Domain Users' }).Count
    if ($n -gt 1) {
        [pscustomobject]@{ Utilisateur = $_.SamAccountName; NbGroupes = $n }
    }
} | Sort-Object NbGroupes -Descending | Format-Table -AutoSize

# -----------------------------------------------------------------
Write-Host "`n=== 5. Politique de mot de passe appliquee ===" -ForegroundColor Cyan
# pwdLastSet = 0 signifie "le mot de passe doit etre change a la prochaine
# ouverture de session" : c'est la traduction dans l'annuaire du parametre
# -ChangePasswordAtLogon.
Get-ADUser -SearchBase $ouUsers -Filter * -Properties pwdLastSet, PasswordExpired |
    Select-Object SamAccountName,
        @{ n = 'pwdLastSet';        e = { $_.pwdLastSet } },
        @{ n = 'ChangementRequis';  e = { $_.pwdLastSet -eq 0 } } |
    Sort-Object SamAccountName | Format-Table -AutoSize

$aChanger = (Get-ADUser -SearchBase $ouUsers -Filter * -Properties pwdLastSet |
             Where-Object { $_.pwdLastSet -eq 0 }).Count
Write-Host ("{0} compte(s) devront changer leur mot de passe a la 1re connexion" -f $aChanger) `
    -ForegroundColor Yellow
