module Update.Editor exposing (update)

{-| Editing the schema on screen: its fields' drafts, the picker, primitives and validations.
Each ends in an edit the core applies or refuses. View.Schema, View.Fields and View.Primitive
show them.
-}

import Dict
import Edit
import Fields exposing (constValue, fieldEdit, parseConst)
import Model exposing (..)
import Request
import Requests exposing (andThen, applyEdit, ask, setParams)
import Route exposing (SchemaTab(..))
import Suggest exposing (moreSuggestions, suggest)


update : EditorMsg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        ToggleEditing ->
            ( { model | editing = not model.editing }, Cmd.none )
                |> andThen (editSchema (\s -> { s | picker = Nothing }))
                |> andThen
                    (if model.editing then
                        \m -> ( m, Cmd.none )

                     else
                        -- editing happens in Details, so Edit opens it, as a tab click would
                        setParams False (\p -> { p | tab = Details })
                    )

        DraftChanged field text ->
            editSchema (setDraft field { text = text, error = Nothing }) model

        CommitDraft field ->
            onCurrent
                (\db _ ws m ->
                    case ws.schema |> Maybe.andThen (\page -> Dict.get (fieldKey field) page.drafts |> Maybe.andThen (\draft -> fieldEdit page field draft.text |> Maybe.map (\( current, edit ) -> ( page.name, draft.text == current, edit )))) of
                        Just ( _, True, _ ) ->
                            ( setSchema db (dropDraft field) m, Cmd.none )

                        Just ( name, False, edit ) ->
                            applyEdit db (AfterDraft name (fieldKey field)) edit m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        RevertDraft field ->
            editSchema (dropDraft field) model

        ApplyEdit edit ->
            onCurrent (\db _ _ -> applyEdit db AfterPlain edit) model

        PickSchema child ->
            onHeader
                (\db page header m ->
                    case page.picker of
                        Just picker ->
                            applyEdit db (AfterPicker page.name) (Edit.AddReference { parent = header.name, relation = picker.relation, child = child }) m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        AddFreeEnumConst field jsonType ->
            onHeader
                (\db page header m ->
                    let
                        textOf f =
                            Dict.get (fieldKey f) page.drafts |> Maybe.map .text |> Maybe.withDefault ""

                        constText =
                            String.trim (textOf (FNewConst field))
                    in
                    case parseConst jsonType constText of
                        Ok const ->
                            applyEdit db
                                (AfterNewEnumConst page.name field)
                                (Edit.UpsertEnumConst header.name
                                    { field = field, const = const, title = textOf (FNewTitle field), description = textOf (FNewDescription field) }
                                )
                                m

                        Err why ->
                            ( setSchema db (setDraft (FNewConst field) { text = constText, error = Just why }) m, Cmd.none )
                )
                model

        SetPrimitive property ->
            onHeader (\db _ header -> applyEdit db AfterPlain (Edit.UpsertItemTypeProperty header.name property)) model

        ChooseFormat prop enumeration property ->
            editSchema (\s -> { s | enumerationChosen = Dict.insert prop enumeration s.enumerationChosen }) model
                |> andThen
                    (case property of
                        Just q ->
                            update (SetPrimitive q)

                        Nothing ->
                            \m -> ( m, Cmd.none )
                    )

        OpenConstraint field const prop ->
            editSchema (\s -> { s | constraintForm = Just { field = field, const = const, prop = prop, format = Nothing, pattern = "", error = Nothing } }) model

        ConstraintFormChanged form ->
            editSchema (\s -> { s | constraintForm = Just { form | error = Nothing } }) model

        SubmitConstraint ->
            onHeader
                (\db page header m ->
                    case page.constraintForm of
                        Just form ->
                            let
                                pattern =
                                    String.trim form.pattern
                            in
                            if form.format == Nothing && pattern == "" then
                                editSchema (\s -> { s | constraintForm = Just { form | error = Just "Enter a pattern, or choose date or date-time." } }) m

                            else
                                applyEdit db
                                    (AfterConstraint page.name)
                                    (Edit.UpsertEnumConstProp header.name
                                        form.field
                                        (constValue form.const)
                                        { prop = form.prop
                                        , format = form.format
                                        , pattern =
                                            if form.format == Nothing then
                                                Just pattern

                                            else
                                                Nothing
                                        }
                                    )
                                    m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        CancelConstraint ->
            editSchema (\s -> { s | constraintForm = Nothing }) model

        Undo ->
            onCurrent (\db _ _ -> ask db (PApply AfterPlain) Request.Undo) model

        Redo ->
            onCurrent (\db _ _ -> ask db (PApply AfterPlain) Request.Redo) model

        OpenPicker relation ->
            pick { relation = relation, text = "", suggestions = [], next = Nothing, error = Nothing } model

        PickerText text ->
            case currentSchema model |> Maybe.andThen .picker of
                Just picker ->
                    pick { picker | text = text, error = Nothing } model

                Nothing ->
                    ( model, Cmd.none )

        PickerScrolled s ->
            moreSuggestions ForPicker s model

        ClosePicker ->
            editSchema (\s -> { s | picker = Nothing }) model


{-| Opens or changes the picker, and asks for what it suggests -}
pick : Picker -> Model -> ( Model, Cmd Msg )
pick picker =
    onHeader
        (\db _ header model ->
            setSchema db (\s -> { s | picker = Just picker }) model
                |> suggest ForPicker db header.kind picker.relation header.name picker.text
        )
