"""Numbers for the lines of a text that is edited line by line (the event sheet, the dialogue), so that a page can say
which line it means while others come and go above it: `LineIds`."""
from editor.sheet_edit import sheet_lines


def _word(line: String) -> String:
    var w = line.split(" ", 1)
    return String(w[0]) if len(w) > 0 else String()


struct LineIds(Movable):
    """The lines of a text (without blanks and comments) and a number for each. A line keeps its number through every edit
    that leaves it in the text, also when its words change; a line that is new, or back, gets one no line had before."""
    var text: String  # as last followed
    var lines: List[String]
    var ids: List[Int]  # from 1
    var last: Int  # the last number given

    def __init__(out self):
        self.text = String()
        self.lines = List[String]()
        self.ids = List[Int]()
        self.last = 0

    def place(self, id: Int) -> Int:
        """Where the line with this number is, -1 when it is gone."""
        for i in range(len(self.ids)):
            if self.ids[i] == id:
                return i
        return -1

    def _new(mut self) -> Int:
        self.last += 1
        return self.last

    def follow(mut self, text: String) -> Bool:
        """The text is `text` now; False when it is what it was.

        One command changes one stretch of the text, so the equal lines before and after it keep their numbers. Between
        them: as many lines as before are the same lines with other words (one replaced; several that still begin with the
        same word: a renamed state, a body that got another place); fewer are the ones that are left (a state goes with
        its transitions), more are the old ones with new ones among them."""
        if text == self.text:
            return False
        var now = sheet_lines(text)
        var n = len(now)
        var m = len(self.lines)
        var a = 0
        while a < min(n, m) and now[a] == self.lines[a]:
            a += 1
        var b = 0  # equal lines at the end
        while b < min(n, m) - a and now[n - 1 - b] == self.lines[m - 1 - b]:
            b += 1
        var ids = List[Int](capacity=n)
        for i in range(a):
            ids.append(self.ids[i])
        if n == m:
            for i in range(a, n - b):
                ids.append(self.ids[i] if n - a - b == 1 or _word(now[i]) == _word(self.lines[i]) else self._new())
        elif n < m:
            var j = a  # the next line that is left
            for i in range(a, m - b):
                if j < n - b and self.lines[i] == now[j]:
                    ids.append(self.ids[i])
                    j += 1
            while j < n - b:
                ids.append(self._new())
                j += 1
        else:
            var i = a  # the next old line
            for j in range(a, n - b):
                if i < m - b and self.lines[i] == now[j]:
                    ids.append(self.ids[i])
                    i += 1
                else:
                    ids.append(self._new())
        for i in range(m - b, m):
            ids.append(self.ids[i])
        self.text = text
        self.lines = now^
        self.ids = ids^
        return True
