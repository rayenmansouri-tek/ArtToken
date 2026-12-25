// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import {Test} from "forge-std/Test.sol";
import {ArtTokenSecurise} from "../src/ArtToken_Securise.sol";

/// Portefeuille qui n'accepte pas les paiements en Ether.
contract SansReception {
    ArtTokenSecurise immutable marche;

    constructor(ArtTokenSecurise m) payable {
        marche = m;
    }

    function offrir(uint id, uint montant) external {
        marche.placerOffre{value: montant}(id);
    }

    function retirer(address payable vers) external {
        marche.retirerCredit(vers);
    }
}

contract ArtTokenSecuriseTest is Test {
    event OeuvreTransferee(uint indexed idOeuvre, address indexed ancien, address indexed nouveau);
    event FraisModifies(uint ancien, uint nouveau);

    ArtTokenSecurise m;
    address admin = makeAddr("admin");
    address artiste = makeAddr("artiste");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address tiers = makeAddr("tiers");
    uint id;

    function setUp() public {
        vm.prank(admin);
        m = new ArtTokenSecurise();
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(tiers, 100 ether);
        vm.prank(artiste);
        id = m.creerOeuvre("ipfs://oeuvre", 10);
    }

    function _proprietaire(uint i) internal view returns (address p) {
        (, p,,,,,) = m.oeuvres(i);
    }

    function _vendreA(address acheteur, uint prix) internal {
        address vendeur = _proprietaire(id);
        vm.prank(vendeur);
        m.mettreEnVente(id, prix);
        vm.prank(acheteur);
        m.acheterOeuvre{value: prix}(id);
    }

    function _encherir(address qui, uint montant) internal {
        vm.prank(qui);
        m.placerOffre{value: montant}(id);
    }

    function _lancer(uint reserve) internal {
        vm.prank(artiste);
        m.lancerEnchere(id, reserve, 24);
    }

    // ---------- Spécifications fonctionnelles ----------

    function test_Spec_Creation() public view {
        (address c, address p, string memory uri,, uint r, bool v, bool e) = m.oeuvres(id);
        assertEq(c, artiste);
        assertEq(p, artiste);
        assertEq(uri, "ipfs://oeuvre");
        assertEq(r, 10);
        assertFalse(v || e);
        assertEq(m.nombreProprietaires(id), 1);
    }

    function test_Spec_ReventePaieVendeurCreateurEtPlateforme() public {
        _vendreA(alice, 10 ether);
        uint avantAlice = alice.balance;
        uint avantArtiste = artiste.balance;
        _vendreA(bob, 20 ether);
        assertEq(alice.balance - avantAlice, 17 ether); // 20 - 5 % - 10 %
        assertEq(artiste.balance - avantArtiste, 2 ether);
        assertEq(m.fraisCollectes(), 1.5 ether); // 5 % de 10 + 5 % de 20
        assertEq(_proprietaire(id), bob);
        assertEq(m.nombreProprietaires(id), 3);
    }

    function test_Spec_EnchereGagnee() public {
        _lancer(1 ether);
        _encherir(alice, 2 ether);
        _encherir(bob, 4 ether);
        assertEq(alice.balance, 100 ether); // remboursée
        skip(24 hours);
        m.cloturerEnchere(id);
        assertEq(_proprietaire(id), bob);
        assertEq(artiste.balance, 3.8 ether); // vendeur et créateur : 85 % + 10 %
        assertEq(m.fraisCollectes(), 0.2 ether);
    }

    function test_Spec_ReserveNonAtteinte() public {
        _lancer(5 ether);
        _encherir(alice, 2 ether);
        skip(24 hours);
        m.cloturerEnchere(id);
        assertEq(_proprietaire(id), artiste);
        assertEq(alice.balance, 100 ether);
        _lancer(1 ether); // l'œuvre peut être remise aux enchères
    }

    function test_Spec_EnchereSansOffre() public {
        _lancer(1 ether);
        skip(24 hours);
        m.cloturerEnchere(id);
        assertEq(_proprietaire(id), artiste);
    }

    function test_Spec_TransfertAnnuleLaVente() public {
        vm.startPrank(artiste);
        m.mettreEnVente(id, 1 ether);
        m.transfererOeuvre(id, alice);
        vm.stopPrank();
        assertEq(_proprietaire(id), alice);
        vm.prank(bob);
        vm.expectRevert("Oeuvre pas en vente");
        m.acheterOeuvre{value: 1 ether}(id);
    }

    function test_Spec_AnnulerVentePuisEnchere() public {
        vm.startPrank(artiste);
        m.mettreEnVente(id, 1 ether);
        m.annulerVente(id);
        m.lancerEnchere(id, 1 ether, 24);
        vm.stopPrank();
    }

    function test_Spec_AdminRetireLesFrais() public {
        _vendreA(alice, 10 ether);
        vm.prank(admin);
        m.retirerFondsPlateforme();
        assertEq(admin.balance, 0.5 ether);
        assertEq(m.fraisCollectes(), 0);
    }

    // ---------- Non-régression, une par fiche d'audit ----------

    function test_F1_VenteReserveeAuProprietaire() public {
        vm.prank(tiers);
        vm.expectRevert("Pas proprietaire");
        m.mettreEnVente(id, 1 ether);
    }

    function test_F2_EtatAJourAvantPaiement() public {
        _vendreA(alice, 1 ether);
        VendeurObservateur v = new VendeurObservateur(m);
        vm.prank(alice);
        m.transfererOeuvre(id, address(v));
        v.vendre(id, 1 ether);
        vm.prank(bob);
        m.acheterOeuvre{value: 1 ether}(id);
        assertEq(v.proprietaireVu(), bob); // déjà à jour pendant le paiement
    }

    function test_F3_AcheteurPaieLePrixEntier() public {
        _vendreA(alice, 10 ether);
        assertEq(alice.balance, 90 ether);
        assertEq(artiste.balance, 9.5 ether);
    }

    function test_F4_TransfertReserveAuProprietaire() public {
        vm.prank(tiers);
        vm.expectRevert("Pas proprietaire");
        m.transfererOeuvre(id, tiers);
    }

    function test_F5_F6_F7_FonctionsReserveesALAdmin() public {
        vm.startPrank(tiers);
        vm.expectRevert("Pas administrateur");
        m.modifierFrais(1);
        vm.expectRevert("Pas administrateur");
        m.modifierProprietaire(tiers);
        vm.expectRevert("Pas administrateur");
        m.retirerFondsPlateforme();
        vm.stopPrank();
    }

    function test_F6_ChangementAdminEnDeuxEtapes() public {
        vm.prank(admin);
        m.modifierProprietaire(alice);
        assertEq(m.proprietairePlateforme(), admin);
        vm.prank(tiers);
        vm.expectRevert("Pas le proprietaire propose");
        m.accepterPropriete();
        vm.prank(alice);
        m.accepterPropriete();
        assertEq(m.proprietairePlateforme(), alice);
    }

    function test_F8_RetraitNeToucheQueLesFrais() public {
        _vendreA(alice, 10 ether);
        vm.prank(alice);
        m.lancerEnchere(id, 1 ether, 24);
        _encherir(bob, 7 ether);
        vm.prank(admin);
        m.retirerFondsPlateforme();
        assertEq(admin.balance, 0.5 ether);
        assertEq(address(m).balance, 7 ether); // l'offre de Bob est intacte
        skip(24 hours);
        m.cloturerEnchere(id);
        assertEq(_proprietaire(id), bob);
    }

    function test_F8_EnvoiDirectRefuse() public {
        vm.prank(alice);
        (bool ok,) = address(m).call{value: 1 ether}("");
        assertFalse(ok);
    }

    function test_F9_Plafonds() public {
        vm.expectRevert("Redevance trop elevee");
        m.creerOeuvre("x", 21);
        vm.prank(admin);
        vm.expectRevert("Frais trop eleves");
        m.modifierFrais(11);
    }

    function test_F10_RemboursementRefuseNeBloquePas() public {
        SansReception s = new SansReception{value: 1 ether}(m);
        _lancer(100);
        s.offrir(id, 1 ether);
        _encherir(alice, 2 ether);
        assertEq(m.credits(address(s)), 1 ether);
        s.retirer(payable(tiers));
        assertEq(tiers.balance, 101 ether);
        assertEq(m.credits(address(s)), 0);
    }

    function test_F11_PasDeVentePendantEnchere() public {
        _lancer(1 ether);
        vm.prank(artiste);
        vm.expectRevert("Enchere active");
        m.mettreEnVente(id, 1 ether);
    }

    function test_F12_PasDeTransfertPendantEnchere() public {
        _lancer(1 ether);
        vm.prank(artiste);
        vm.expectRevert("Enchere active");
        m.transfererOeuvre(id, alice);
    }

    function test_F13_ProprietaireNePeutPasEncherir() public {
        vm.deal(artiste, 1 ether);
        _lancer(100);
        vm.prank(artiste);
        vm.expectRevert("Auto-enchere interdite");
        m.placerOffre{value: 1 ether}(id);
    }

    function test_F14_ParametresInvalides() public {
        vm.startPrank(artiste);
        vm.expectRevert("Duree invalide");
        m.lancerEnchere(id, 100, 0);
        vm.expectRevert("Duree invalide");
        m.lancerEnchere(id, 100, 721);
        vm.expectRevert("Prix trop bas");
        m.mettreEnVente(id, 0);
        vm.expectRevert("Adresse invalide");
        m.transfererOeuvre(id, address(0));
        vm.expectRevert("Pas proprietaire");
        m.mettreEnVente(999, 100);
        vm.stopPrank();
    }

    function test_F15_EnchereInexistanteOuDejaCloturee() public {
        vm.expectRevert("Pas d'enchere");
        m.cloturerEnchere(id);
        _lancer(100);
        skip(24 hours);
        m.cloturerEnchere(id);
        vm.expectRevert("Pas d'enchere");
        m.cloturerEnchere(id);
    }

    function test_F16_FraisNonNulsAuPrixMinimum() public {
        _vendreA(alice, 100);
        assertEq(m.fraisCollectes(), 5);
    }

    function test_F17_EvenementsEmis() public {
        vm.expectEmit(address(m));
        emit OeuvreTransferee(id, artiste, alice);
        vm.prank(artiste);
        m.transfererOeuvre(id, alice);
        vm.expectEmit(address(m));
        emit FraisModifies(5, 7);
        vm.prank(admin);
        m.modifierFrais(7);
    }

    // ---------- Fuzzing ----------

    function testFuzz_PartsEgalesAuPrix(uint96 prix, uint8 frais, uint8 redevance) public {
        uint p = bound(prix, 100, 50 ether);
        vm.prank(admin);
        m.modifierFrais(bound(frais, 0, 10));
        vm.prank(tiers);
        id = m.creerOeuvre("f", bound(redevance, 0, 20));
        vm.prank(tiers);
        m.transfererOeuvre(id, artiste); // vendeur différent du créateur
        uint avant = tiers.balance;
        _vendreA(alice, p);
        assertEq(artiste.balance + (tiers.balance - avant) + m.fraisCollectes(), p);
        assertGe(artiste.balance, (p * 70) / 100);
    }
}

/// Vendeur qui note, au moment où il est payé, le propriétaire enregistré.
contract VendeurObservateur {
    ArtTokenSecurise immutable marche;
    address public proprietaireVu;
    uint id;

    constructor(ArtTokenSecurise m) {
        marche = m;
    }

    function vendre(uint i, uint prix) external {
        id = i;
        marche.mettreEnVente(i, prix);
    }

    receive() external payable {
        (, proprietaireVu,,,,,) = marche.oeuvres(id);
    }
}
