module Changed exposing (comparedArrived, ownArrived)

{-| What a new list of edits does to the Changes view. What the person chose in a list, by
index, holds only while it is the same list.
-}

import Json.Encode as E
import Model exposing (Changes, ChangesPage)
import Route exposing (Source)


{-| The workspace's own changes, as they are now -}
ownArrived : { own : Changes, changed : List String, unsaved : Int } -> ChangesPage -> ChangesPage
ownArrived { own, changed, unsaved } page =
    { page
        | own = Just own
        , changed = changed
        , unsaved = unsaved
        , error = Nothing
        , confirmRevert =
            if Maybe.map (sameEdits own) page.own == Just True then
                page.confirmRevert

            else
                Nothing
    }


{-| The edits that would make the workspace match another taxonomy -}
comparedArrived : Source -> Changes -> ChangesPage -> ChangesPage
comparedArrived other changes page =
    let
        same c =
            c.with == other && sameEdits changes c.changes
    in
    { page
        | compared = Just { with = other, changes = changes }
        , compareError = Nothing
        , unticked =
            if Maybe.map same page.compared == Just True then
                page.unticked

            else
                []
    }


sameEdits : Changes -> Changes -> Bool
sameEdits a b =
    List.map (E.encode 0) a.edits == List.map (E.encode 0) b.edits
