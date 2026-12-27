"""Commands for the names and groups of bodies (#10; editor/names.mojo). A line that changes something is one undo step, and a
line that changes nothing is refused.

    name_selection [<text...>]    the selected body is called this; several get a number each, in the order of the list
                                  (`火把 1`, `火把 2`), past those that other bodies have; without text they have no name of their own any more
    group_selection [<text...>]   the selected bodies are in this group and in no other; without text in none
    select_group <handle> [add|remove]   the selection is every body of the group that this one is in, or those too, or all but those
    ungroup <handle>              the group that this one is in is no more; its bodies stay"""
from std.collections import Set

from editor.ext import Command
from editor.state import Editor, NameChange, check_label


def _selected(ed: Editor, what: String) raises -> List[Int64]:
    """The selected bodies in the order of the list."""
    var out = ed.bodies_of(["selection"], 0, what)
    if len(out) == 0:
        raise Error(what + ": no body (the selection is empty)")
    sort(out, _by_slot)
    return out^


def _by_slot(a: Int64, b: Int64) -> Bool:
    return (a & 0xFFFFFFFF) < (b & 0xFFFFFFFF)


def _group_of(ed: Editor, word: String, what: String) raises -> String:
    var h = ed.bodies_of([word], 0, what)
    var g = ed.names.groups.get(h[0]) if len(h) == 1 else None
    if not g:
        raise Error(what + ": " + word + " is in no group")
    return g.value()


struct NameSelection(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "name_selection"

    @staticmethod
    def source() -> String:
        return "editor.builtin_names"

    @staticmethod
    def text_from() -> Int:
        return 1

    def run(self, mut ed: Editor, args: List[String]) raises:
        """name_selection [<text...>]"""
        var hs = _selected(ed, "name_selection")
        var text = String(" ").join(args)
        if text.strip() != "":
            text = check_label(text)
        else:
            text = String()
        var changes = List[NameChange](capacity=len(hs))
        var taken = Set[String]()  # the names of the others: the numbers go on after theirs
        if len(hs) > 1 and text != "":
            var here = Set[Int64](hs)
            for e in ed.names.names.items():
                if e.key not in here and ed.world.is_alive(e.key):
                    taken.add(e.value)
        var n = 0
        for i in range(len(hs)):
            var says = text.copy()
            if len(hs) > 1 and text != "":
                n += 1
                while text + " " + String(n) in taken:
                    n += 1
                says = check_label(text + " " + String(n))
            changes.append(ed.names.change(hs[i], False, says^))
        ed.names_commit(changes^, "name_selection")


struct GroupSelection(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "group_selection"

    @staticmethod
    def source() -> String:
        return "editor.builtin_names"

    @staticmethod
    def text_from() -> Int:
        return 1

    def run(self, mut ed: Editor, args: List[String]) raises:
        """group_selection [<text...>]"""
        var hs = _selected(ed, "group_selection")
        var text = String(" ").join(args)
        text = check_label(text) if text.strip() != "" else String()
        var changes = List[NameChange](capacity=len(hs))
        for h in hs:
            changes.append(ed.names.change(h, True, text.copy()))
        ed.names_commit(changes^, "group_selection")


struct SelectGroup(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "select_group"

    @staticmethod
    def source() -> String:
        return "editor.builtin_names"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """select_group <handle> [add|remove]"""
        if len(args) < 1 or len(args) > 2 or (len(args) == 2 and args[1] != "add" and args[1] != "remove"):
            raise Error("select_group: expected <handle> [add|remove]")
        var group = _group_of(ed, args[0], "select_group")
        if len(args) == 2 and args[1] == "remove":
            var kept = List[Int64]()
            for h in ed.selection:
                if ed.names.groups.get(h).or_else(String()) != group:
                    kept.append(h)
            ed.selection = kept^
            return
        var hs = ed.names.members(group, ed.world.bodies())
        if len(args) == 1:
            ed.clear_selection()
        ed.add_to_selection(hs)


struct Ungroup(Command):
    def __init__(out self):
        pass

    @staticmethod
    def name() -> String:
        return "ungroup"

    @staticmethod
    def source() -> String:
        return "editor.builtin_names"

    def run(self, mut ed: Editor, args: List[String]) raises:
        """ungroup <handle>"""
        if len(args) != 1:
            raise Error("ungroup: expected <handle>")
        var changes = List[NameChange]()
        for h in ed.names.members(_group_of(ed, args[0], "ungroup"), ed.world.bodies()):
            changes.append(ed.names.change(h, True, String()))
        ed.names_commit(changes^, "ungroup")
