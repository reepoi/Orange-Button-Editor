module AnswerTest exposing (suite)

{-| An answer in the form expected is read, and any other says where it is wrong. The browser
tests check that every real answer is in that form. -}

import Answer
import Expect
import Json.Decode as D
import Json.Encode as E
import Taxonomy
import Test exposing (Test, describe, test)


answer : String -> D.Value
answer json =
    D.decodeString D.value json |> Result.withDefault E.null


suite : Test
suite =
    describe "Answer"
        [ test "no rows is an empty list" <|
            \_ ->
                Answer.read (Answer.rows Taxonomy.userDecoder) (answer """{"rows": []}""")
                    |> Expect.equal (Ok [])
        , test "a row in another form is an error that says where, not an empty list" <|
            \_ ->
                Answer.read (Answer.rows (D.field "name" D.string)) (answer """{"rows": [{"name": "A"}, {"name": 5}]}""")
                    |> Expect.equal (Err "The editor could not read the answer (rows.1.name: Expecting a STRING).")
        , test "an answer without its rows is an error" <|
            \_ ->
                Answer.read (Answer.rows D.value) (answer "{}") |> Expect.err
        , test "a file that is not from GitHub has null for GitHub's facts" <|
            \_ ->
                Answer.read Answer.opened (answer """{"commit": null, "path": null, "branch": null, "pull": null, "baseUnreadable": false, "problems": []}""")
                    |> Expect.equal (Ok { commit = Nothing, path = Nothing, branch = Nothing, pull = Nothing, baseUnreadable = False, problems = [] })
        , test "a pull request in another form is not taken for none" <|
            \_ ->
                Answer.read Answer.opened (answer """{"commit": null, "path": null, "branch": null, "pull": {"repo": "a/b"}, "baseUnreadable": false, "problems": []}""")
                    |> Expect.err
        , test "what is wrong in a value that may be null is named" <|
            \_ ->
                Answer.read (D.field "branch" (D.nullable (D.field "repo" D.string))) (answer """{"branch": {"repo": 5}}""")
                    |> Expect.equal (Err "The editor could not read the answer (branch.repo: Expecting a STRING).")
        ]
