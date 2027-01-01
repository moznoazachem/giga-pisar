// The edits of a draft: only what changed, never in the middle of a character.
@main enum Test {
    static func main() {
        precondition(DraftEdit.between("Слушай", "Слушай") == nil)
        precondition(DraftEdit.between("", "Да") == DraftEdit(at: 0, delete: 0, insert: "Да"))
        precondition(DraftEdit.between("Слушай, я", "Слушай я") == DraftEdit(at: 6, delete: 3, insert: " я"))
        precondition(DraftEdit.between("а 😀 б", "а 😃 б") == DraftEdit(at: 2, delete: 4, insert: "😃 б"))
        precondition(DraftEdit.between("Раз два", "") == DraftEdit(at: 0, delete: 7, insert: ""))
        print("live typing: OK")
    }
}
