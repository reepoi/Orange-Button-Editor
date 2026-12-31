module Dialogs exposing
    ( changeDialog
    , closeDialogOf
    , commitsOnto
    , isAbout
    , moveDialog
    , newRelation
    , setNew
    , setProgress
    , showDialog
    )

{-| Changing the open dialog, and what its forms work out.
-}

import Edit exposing (Relation(..))
import Model exposing (..)


{-| The relation new references of a kind use, when it has one choice -}
childRelation : String -> Maybe Relation
childRelation kind =
    case kind of
        "element" ->
            Just AllOf

        "item_type" ->
            Just AllOf

        "array" ->
            Just AllOf

        _ ->
            Nothing


{-| The relation a new schema's references use: for an array, how its items are chosen -}
newRelation : NewSchema -> Maybe Relation
newRelation d =
    if d.kind == "array" then
        Just d.itemsAre

    else
        childRelation d.kind


{-| Opens a dialog -}
showDialog : DialogBody -> Model -> Model
showDialog body model =
    { model | dialog = Just { body = body, progress = NotSent } }


{-| The tab a dialog is about -}
dialogTab : Dialog -> Maybe String
dialogTab dialog =
    case dialog.body of
        AboutTab db _ ->
            Just db

        SignInDialog _ ->
            Nothing


{-| Whether the open dialog is about this tab -}
isAbout : String -> Model -> Bool
isAbout db model =
    Maybe.andThen dialogTab model.dialog == Just db


{-| A tab got a new name: the dialog about it goes along -}
moveDialog : String -> String -> Dialog -> Dialog
moveDialog from to dialog =
    case dialog.body of
        AboutTab db body ->
            if db == from then
                { dialog | body = AboutTab to body }

            else
                dialog

        SignInDialog _ ->
            dialog


setProgress : Progress -> Model -> Model
setProgress progress model =
    { model | dialog = Maybe.map (\d -> { d | progress = progress }) model.dialog }


{-| Changes what a dialog about a tab holds -}
changeDialog : (TabDialog -> TabDialog) -> Model -> Model
changeDialog f model =
    case model.dialog of
        Just dialog ->
            case dialog.body of
                AboutTab db body ->
                    { model | dialog = Just { dialog | body = AboutTab db (f body) } }

                SignInDialog _ ->
                    model

        Nothing ->
            model


{-| Changes the new schema's form -}
setNew : (NewSchema -> NewSchema) -> TabDialog -> TabDialog
setNew f dialog =
    case dialog of
        NewDialog d ->
            NewDialog (f d)

        _ ->
            dialog


{-| Closes the dialog when it is about this tab: what it asked for is done -}
closeDialogOf : String -> Model -> Model
closeDialogOf db model =
    if isAbout db model then
        { model | dialog = Nothing }

    else
        model


{-| The branch a save can commit onto: the workspace's, but for a pull request only when the
person signed in opened it. Anyone else's edits go to a branch of their own. -}
commitsOnto : GitHubInfo -> SavedState -> Maybe { repo : String, branch : String }
commitsOnto gitHub saved =
    case saved.pull of
        Just pr ->
            if Maybe.map .login gitHub.user == Just pr.author then
                saved.branch

            else
                Nothing

        Nothing ->
            saved.branch
