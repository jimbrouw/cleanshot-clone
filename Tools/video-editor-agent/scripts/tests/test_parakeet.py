"""Parakeet adapter tests: token merging and settings. No model, no network."""
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

SPEC = importlib.util.spec_from_file_location(
    "editor_parakeet", Path(__file__).resolve().parents[2] / "tools/editor/parakeet.py")
parakeet = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(parakeet)


def tok(text, start, end, confidence=0.9):
    return {"text": text, "start": start, "end": end, "duration": end - start, "confidence": confidence}


class MergeTokensTests(unittest.TestCase):
    def test_pieces_join_into_words_with_outer_timings(self):
        words = parakeet.merge_tokens([tok(" I", 0.0, 0.16), tok(" w", 0.48, 0.56, 0.98),
                                       tok("on", 0.56, 0.72, 0.7), tok(" races", 0.8, 1.1),
                                       tok(".", 1.1, 1.12)])
        self.assertEqual([w["text"] for w in words], ["I", "won", "races."])
        self.assertEqual((words[1]["start"], words[1]["end"]), (0.48, 0.72))
        self.assertEqual(words[1]["confidence"], 0.7)  # weakest piece wins

    def test_first_token_without_space_starts_a_word_and_blanks_are_skipped(self):
        words = parakeet.merge_tokens([tok("Hey", 0.0, 0.2), tok(" ", 0.2, 0.3), tok(" you", 0.3, 0.5)])
        self.assertEqual([w["text"] for w in words], ["Hey", "you"])

    def test_output_shape_matches_catalog_and_qa_reader(self):
        words = parakeet.words_from_output({"sentences": [{"tokens": [tok(" a", 1, 2)]},
                                                          {"tokens": [tok(" b", 3, 4)]}]})
        self.assertEqual([(w["text"], w["start"], w["end"]) for w in words], [("a", 1.0, 2.0), ("b", 3.0, 4.0)])


class SettingsTests(unittest.TestCase):
    def test_environment_wins_and_env_file_fills_gaps_without_quotes(self):
        with tempfile.TemporaryDirectory(prefix="parakeet tests ") as temp:
            env_file = Path(temp) / ".env"
            env_file.write_text('PARAKEET_BIN="/x y/parakeet-mlx"\nexport PARAKEET_MODEL=from-file\nOTHER=1\n')
            with mock.patch.dict(os.environ, {"PARAKEET_MODEL": "from-env", "PARAKEET_BIN": ""}, clear=False):
                cfg = parakeet.settings(env_file)
        self.assertEqual(cfg["PARAKEET_BIN"], "/x y/parakeet-mlx")
        self.assertEqual(cfg["PARAKEET_MODEL"], "from-env")
        self.assertNotIn("OTHER", cfg)

    def test_missing_binary_is_a_clear_error(self):
        with tempfile.TemporaryDirectory() as temp:
            media = Path(temp) / "a.wav"
            media.write_bytes(b"")
            env_file = Path(temp) / ".env"
            env_file.write_text("")
            with mock.patch.dict(os.environ, {"PARAKEET_BIN": ""}, clear=False):
                with self.assertRaisesRegex(ValueError, "PARAKEET_BIN"):
                    parakeet.transcribe(media, env_file=env_file)


if __name__ == "__main__":
    unittest.main()
