module Dialogs exposing
    ( closeDialogOf
    , commitsOnto
    , dialogDb
    , editDialog
    , edited
    , editSave
    , newRelation
    , refuse
    , setDialogDb
    , setNew
    , setProgress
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


{-| The tab a dialog is about -}
dialogDb : Dialog -> Maybe String
dialogDb dialog =
    case dialog of
        RenameDialog d ->
            Just d.db

        DeleteDialog d ->
            Just d.db

        NewDialog d ->
            Just d.db

        CloseWorkspaceDialog d ->
            Just d.db

        SignInDialog _ ->
            Nothing

        SaveDialog d ->
            Just d.db

        SavedDialog d ->
            Just d.db

        PullDialog d ->
            Just d.db

        ReviewDialog d ->
            Just d.db

        MergeDialog d ->
            Just d.db


setDialogDb : String -> Dialog -> Dialog
setDialogDb db dialog =
    case dialog of
        RenameDialog d ->
            RenameDialog { d | db = db }

        DeleteDialog d ->
            DeleteDialog { d | db = db }

        NewDialog d ->
            NewDialog { d | db = db }

        CloseWorkspaceDialog d ->
            CloseWorkspaceDialog { d | db = db }

        SignInDialog _ ->
            dialog

        SaveDialog d ->
            SaveDialog { d | db = db }

        SavedDialog d ->
            SavedDialog { d | db = db }

        PullDialog d ->
            PullDialog { d | db = db }

        ReviewDialog d ->
            ReviewDialog { d | db = db }

        MergeDialog d ->
            MergeDialog { d | db = db }


{-| How sending the dialog's form is going, for the ones that send one to GitHub -}
setProgress : Progress -> Dialog -> Dialog
setProgress progress dialog =
    case dialog of
        SignInDialog d ->
            SignInDialog { d | progress = progress }

        SaveDialog d ->
            SaveDialog { d | progress = progress }

        PullDialog d ->
            PullDialog { d | progress = progress }

        ReviewDialog d ->
            ReviewDialog { d | progress = progress }

        MergeDialog d ->
            MergeDialog { d | progress = progress }

        _ ->
            dialog


editDialog : (Dialog -> Dialog) -> Model -> ( Model, Cmd Msg )
editDialog f model =
    ( { model | dialog = Maybe.map f model.dialog }, Cmd.none )


setNew : (NewSchema -> NewSchema) -> Model -> Model
setNew f model =
    case model.dialog of
        Just (NewDialog d) ->
            { model | dialog = Just (NewDialog (f d)) }

        _ ->
            model


{-| A changed form's last refusal no longer holds; one being sent still is -}
edited : Progress -> Progress
edited progress =
    case progress of
        Refused _ ->
            NotSent

        _ ->
            progress


{-| Changes the save form, whose last refusal no longer holds -}
editSave : (SaveForm -> SaveForm) -> Model -> ( Model, Cmd Msg )
editSave f =
    editDialog
        (\dialog ->
            case dialog of
                SaveDialog d ->
                    SaveDialog (f { d | progress = edited d.progress })

                _ ->
                    dialog
        )


refuse : String -> Model -> ( Model, Cmd Msg )
refuse why =
    editDialog (setProgress (Refused why))


{-| Closes the dialog when it is about this tab: what it asked for is done -}
closeDialogOf : String -> Model -> Model
closeDialogOf db model =
    if Maybe.andThen dialogDb model.dialog == Just db then
        { model | dialog = Nothing }

    else
        model


{-| Opens a dialog that needs GitHub, or asks to sign in first and then does what was asked -}
signedIn : Msg -> (Model -> ( Model, Cmd Msg )) -> Model -> ( Model, Cmd Msg )
signedIn msg go model =
    if model.gitHub.user == Nothing then
        ( { model | dialog = Just (SignInDialog { token = "", progress = NotSent, andThen = Just msg }) }, Cmd.none )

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
