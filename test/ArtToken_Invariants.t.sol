// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import {Test} from "forge-std/Test.sol";
import {ArtTokenSecurise} from "../src/ArtToken_Securise.sol";

/// Joue des séquences aléatoires d'actions valides sur la place de marché.
contract Scenario is Test {
    ArtTokenSecurise public m;
    address public admin;
    address[4] public acteurs;
    uint public ventes;
    uint public offres;
    uint public clotures;

    constructor(ArtTokenSecurise _m, address _admin) {
        m = _m;
        admin = _admin;
        for (uint i; i < 4; i++) {
            acteurs[i] = makeAddr(string.concat("acteur", vm.toString(i)));
            vm.deal(acteurs[i], 1_000 ether);
        }
        for (uint i; i < 3; i++) {
            vm.prank(acteurs[i]);
            m.creerOeuvre("ipfs://x", i * 10);
        }
    }

    function _id(uint g) internal pure returns (uint) {
        return (g % 3) + 1;
    }

    function _etat(uint id) internal view returns (address p, uint prix, bool v, bool e) {
        (, p,, prix,, v, e) = m.oeuvres(id);
    }

    function vendre(uint g, uint prix) external {
        (address p,,, bool e) = _etat(_id(g));
        if (e) return;
        vm.prank(p);
        m.mettreEnVente(_id(g), bound(prix, 100, 20 ether));
    }

    function acheter(uint g, uint a) external {
        (address p, uint prix, bool v,) = _etat(_id(g));
        address qui = acteurs[a % 4];
        if (!v || qui == p || qui.balance < prix) return;
        vm.prank(qui);
        m.acheterOeuvre{value: prix}(_id(g));
        ventes++;
    }

    function encherir(uint g, uint a, uint montant) external {
        uint id = _id(g);
        (address p,, bool v, bool e) = _etat(id);
        if (v) return;
        if (!e) {
            vm.prank(p);
            m.lancerEnchere(id, 1 ether, 24);
        }
        (uint max,, uint fin,,) = m.encheres(id);
        address qui = acteurs[a % 4];
        montant = bound(montant, max + 1, max + 5 ether);
        if (qui == p || block.timestamp >= fin || qui.balance < montant) return;
        vm.prank(qui);
        m.placerOffre{value: montant}(id);
        offres++;
    }

    function cloturer(uint g) external {
        uint id = _id(g);
        (,,, bool e) = _etat(id);
        if (!e) return;
        (,, uint fin,,) = m.encheres(id);
        if (block.timestamp < fin) vm.warp(fin);
        m.cloturerEnchere(id);
        clotures++;
    }

    function administrer(uint frais) external {
        vm.startPrank(admin);
        m.modifierFrais(bound(frais, 0, 10));
        if (m.fraisCollectes() > 0) m.retirerFondsPlateforme();
        vm.stopPrank();
    }
}

contract ArtTokenInvariants is Test {
    ArtTokenSecurise m;
    Scenario s;

    function setUp() public {
        address admin = makeAddr("admin");
        vm.prank(admin);
        m = new ArtTokenSecurise();
        s = new Scenario(m, admin);
        targetContract(address(s));
    }

    /// Le solde couvre exactement les offres en cours, les frais et les crédits.
    function invariant_SoldeEgalAuxEngagements() public view {
        uint du = m.fraisCollectes();
        for (uint id = 1; id <= 3; id++) {
            (,,,,,, bool e) = m.oeuvres(id);
            (uint max,,,,) = m.encheres(id);
            if (e) du += max;
        }
        for (uint i; i < 4; i++) du += m.credits(s.acteurs(i));
        assertEq(address(m).balance, du);
    }

    /// Une œuvre n'est jamais à la fois en vente et aux enchères ; l'historique finit par le propriétaire.
    function invariant_EtatCoherent() public view {
        for (uint id = 1; id <= 3; id++) {
            (, address p,,,, bool v, bool e) = m.oeuvres(id);
            assertFalse(v && e);
            assertEq(m.historiquesProprietaires(id, m.nombreProprietaires(id) - 1), p);
        }
    }
}
