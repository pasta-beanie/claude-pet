"""python3 test_pet_hook.py     which words count as this turn's last reply."""
import json
import tempfile
import unittest

import pet_hook


def user(text, **extra):
    return {"type": "user", "message": {"content": text}, **extra}


def said(text):
    return {"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}}


TOOL = [{"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Bash", "input": {}}]}},
        {"type": "user", "message": {"content": [{"type": "tool_result", "content": "ok"}]}}]


class LastReply(unittest.TestCase):
    def reply(self, *rows):
        with tempfile.NamedTemporaryFile("w", suffix=".jsonl") as f:
            f.write("".join(json.dumps(r) + "\n" for r in rows))
            f.flush()
            return pet_hook.last_reply({"transcript_path": f.name})

    def test_text_before_tool_calls_counts(self):
        self.assertEqual(self.reply(user("1"), said("one"), *TOOL), "one")

    def test_an_earlier_turns_reply_is_not_shown_again(self):
        self.assertEqual(self.reply(user("1"), said("one"), user("2"), *TOOL), "")

    def test_rows_the_app_adds_mid_turn_do_not_end_it(self):
        self.assertEqual(self.reply(user("1"), said("one"), user("a skill", isMeta=True), *TOOL), "one")


class Folder(unittest.TestCase):
    def test_a_worktree_counts_as_its_repository(self):
        tree = "/work/bnsh/.claude/worktrees/fix-123"
        self.assertEqual(pet_hook.project(tree), "bnsh")
        self.assertEqual(pet_hook.folder_id(tree), pet_hook.folder_id("/work/bnsh"))


if __name__ == "__main__":
    unittest.main()
