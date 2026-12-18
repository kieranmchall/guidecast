"""Synthetic AAPT2 fixtures for the unsigned TV package checks."""
import unittest
import xml.etree.ElementTree as ET

import check


TREE = """  E: application (line=10)
    A: http://schemas.android.com/apk/res/android:dataExtractionRules(0x0101063e)=@0x7f120000
"""
TABLE = """Package name=com.kieranmchall.guidecast id=7f
  type xml id=12 entryCount=2
    resource 0x7f120000 xml/data_extraction_rules
      () (file) res/a1.xml type=XML
    resource 0x7f120001 xml/other
      () (file) res/other.xml type=XML
"""


class BackupChecks(unittest.TestCase):
    def test_resolve_compiled_reference_with_shortened_filename(self):
        self.assertEqual(check.transfer_resource(TREE, TABLE, ["res/a1.xml"]), "res/a1.xml")

    def test_reject_unlinked_missing_duplicate_and_qualified_resources(self):
        alternate = "      (v31) (file) res/other.xml type=XML\n"
        for tree, table, names in (
            ("", TABLE, ["res/a1.xml"]),
            (TREE.replace("7f120000", "7f120001"), TABLE, ["res/a1.xml", "res/other.xml"]),
            (TREE, TABLE.replace("xml/data_extraction_rules", "xml/unrelated"), ["res/a1.xml"]),
            (TREE, TABLE, []),
            (TREE, TABLE, ["res/a1.xml", "res/a1.xml"]),
            (TREE, TABLE.replace("    resource 0x7f120001", alternate + "    resource 0x7f120001"),
             ["res/a1.xml", "res/other.xml"]),
        ):
            with self.subTest(tree=tree, table=table, names=names), self.assertRaises(SystemExit):
                check.transfer_resource(tree, table, names)

    def test_both_modes_must_exclude_entire_domains(self):
        path = check.SOURCE / "res/xml/data_extraction_rules.xml"
        check.transfer_policy(ET.parse(path).getroot())
        for mode in ("cloud-backup", "device-transfer"):
            for change in ("missing", "partial", "include", "duplicate"):
                rules = ET.parse(path).getroot()
                section = rules.find(mode)
                item = section.find("exclude[@domain='database']")
                if change == "missing":
                    section.remove(item)
                elif change == "partial":
                    item.set("path", "subset")
                elif change == "include":
                    ET.SubElement(section, "include", domain="file", path=".")
                else:
                    ET.SubElement(rules, mode)
                with self.subTest(mode=mode, change=change), self.assertRaises(SystemExit):
                    check.transfer_policy(rules)
