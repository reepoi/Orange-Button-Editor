module Dialogs exposing
    ( changeDialog
    , closeDialogOf
    , commitsOnto
    , dialogTab
    , editDialog
    , editSave
    , isAbout
    , moveDialog
    , newRelation
    , refuse
    , setNew
    , setProgress
    , setToken
    , showDialog
    , signedIn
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


refuse : String -> Model -> ( Model, Cmd Msg )
refuse why model =
    ( setProgress (Refused why) model, Cmd.none )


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


{-| The person changed the form: its last refusal no longer holds. One being sent still is. -}
edited : Model -> Model
edited model =
    case Maybe.map .progress model.dialog of
        Just (Refused _) ->
            setProgress NotSent model

        _ ->
            model


{-| The person changes a dialog about a tab -}
editDialog : (TabDialog -> TabDialog) -> Model -> ( Model, Cmd Msg )
editDialog f model =
    ( edited (changeDialog f model), Cmd.none )


setToken : String -> Model -> Model
setToken token model =
    case model.dialog of
        Just dialog ->
            case dialog.body of
                SignInDialog d ->
                    edited { model | dialog = Just { dialog | body = SignInDialog { d | token = token } } }

                AboutTab _ _ ->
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


{-| The person changes the save form -}
editSave : (SaveForm -> SaveForm) -> Model -> ( Model, Cmd Msg )
editSave f =
    editDialog
        (\dialog ->
            case dialog of
                SaveDialog d ->
                    SaveDialog (f d)

                _ ->
                    dialog
        )


{-| Closes the dialog when it is about this tab: what it asked for is done -}
closeDialogOf : String -> Model -> Model
closeDialogOf db model =
    if isAbout db model then
        { model | dialog = Nothing }

    else
        model


{-| Opens a dialog that needs GitHub, or asks to sign in first and then does what was asked -}
signedIn : Msg -> (Model -> ( Model, Cmd Msg )) -> Model -> ( Model, Cmd Msg )
signedIn msg go model =
    if model.gitHub.user == Nothing then
        ( showDialog (SignInDialog { token = "", andThen = Just msg }) model, Cmd.none )

    else
        go model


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
