"""Protect the editor's disabled Kind semantics at the shared-control boundary."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]
class CRTDropdownAdoptionTests(unittest.TestCase):
    def test_native_choices_use_picker_selection_disabled_trait(self):
        # macOS Picker ignores ordinary .disabled on its Text options.
        # Keep disabled choices visible but prevent native pointer/keyboard selection.
        source = (ROOT / 'Sources/TicToolsTheme/Controls.swift').read_text()
        self.assertIn('.selectionDisabled(!choice.isEnabled)', source)
        self.assertIn('.selectionDisabled(!options[index].isEnabled)', source)

    def test_kind_uses_shared_choices_and_keeps_disabled_switch(self):
        source = (ROOT / 'Sources/SnippetBar/SnippetSettingsView.swift').read_text()
        start = source.index('EditorRow(L("Kind"))')
        kind = source[start:source.index('if !canChooseSwitch', start)]
        self.assertIn('ThemedMenuPicker', kind)
        self.assertIn('SnippetDocument.Kind.text, L("Copy/Paste")', kind)
        self.assertIn('SnippetDocument.Kind.switch, L("Switch"), isEnabled: canChooseSwitch', kind)
        self.assertIn('document.switchCount < 3 || state.kind == .switch', source)
