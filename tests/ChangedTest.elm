module ChangedTest exposing (suite)

{-| What the person chose in a list of edits is kept only while the list stays the same: the
choices are indexes, which into another list would mean other edits. -}

import Changed exposing (comparedArrived, ownArrived)
import Edit
import Expect
import Model exposing (Changes, ChangesPage, emptyChanges)
import Route exposing (Source(..))
import Test exposing (Test, describe, test)


{-| A list of edits, each describing one schema -}
describing : List String -> Changes
describing names =
    { edits = List.map (\n -> Edit.encode (Edit.SetDescription n "Edited.")) names
    , needs = List.indexedMap (\i _ -> [ i ]) names
    , neededBy = List.indexedMap (\i _ -> [ i ]) names
    , log = []
    }


own : List String -> { own : Changes, changed : List String, unsaved : Int }
own names =
    { own = describing names, changed = names, unsaved = List.length names }


{-| Asked to take back the second of two changes -}
confirming : ChangesPage
confirming =
    emptyChanges "o/r" |> ownArrived (own [ "A", "B" ]) |> (\page -> { page | confirmRevert = Just [ 1 ] })


{-| Compared with the bundled file, the second of two edits unticked -}
comparing : ChangesPage
comparing =
    emptyChanges "o/r" |> comparedArrived Bundled (describing [ "A", "B" ]) |> (\page -> { page | unticked = [ 1 ] })


suite : Test
suite =
    describe "A new list of edits"
        [ test "the same changes keep the question whether to take one back" <|
            \_ -> (ownArrived (own [ "A", "B" ]) confirming).confirmRevert |> Expect.equal (Just [ 1 ])
        , test "as many changes, but others, close it" <|
            \_ -> (ownArrived (own [ "A", "C" ]) confirming).confirmRevert |> Expect.equal Nothing
        , test "more changes close it" <|
            \_ -> (ownArrived (own [ "A", "B", "C" ]) confirming).confirmRevert |> Expect.equal Nothing
        , test "the same comparison keeps what is unticked" <|
            \_ -> (comparedArrived Bundled (describing [ "A", "B" ]) comparing).unticked |> Expect.equal [ 1 ]
        , test "other edits tick everything again" <|
            \_ -> (comparedArrived Bundled (describing [ "A", "C" ]) comparing).unticked |> Expect.equal []
        , test "so does another file, though its edits are the same" <|
            \_ -> (comparedArrived (Local 1) (describing [ "A", "B" ]) comparing).unticked |> Expect.equal []
        ]
