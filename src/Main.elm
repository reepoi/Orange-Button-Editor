module Main exposing (main)

{-| The editor: workspaces, each with a list of schemas on the left and the selected
schema on the right (design doc, Workspace UI). What it knows is in Model, and what it shows in
View. Here is how it starts and what each message does, but for the dialogs' (Update.Dialog); Answers has what each answer from the
bridge does.
-}

import Answer
import Answers exposing (changeLogMarkdown, respond, searchLabel, setUser)
import Browser
import Browser.Dom as Dom
import Browser.Navigation as Nav
import Dialogs exposing (showDialog)
import Dict
import Edit
import Fields exposing (constValue, fieldEdit, parseConst)
import File
import File.Select
import GitHub exposing (GitHubLink(..), defaultBranchOf, gitHubLink, shownSuggestions, sourceSuggestions)
import Json.Decode as D
import Model exposing (..)
import Ports
import Query
import Random
import Request exposing (Request)
import Requests exposing (andThen, applyEdit, ask, closeWorkspace, forEdit, forget, isSearchSuggest, loadExample, loadForks, loadMore, loadRefs, openTab, query, refreshPull, send, setParams, setSourceField, show)
import Route exposing (SchemaTab(..), Source(..))
import Search
import Set
import Suggest exposing (blankOffer, moreSuggestions, searchUpdated, suggest, visibleCompletions)
import Task
import Update.Dialog as Dialog
import Url exposing (Url)
import View exposing (view)


main : Program D.Value Model Msg
main =
    Browser.application
        { init = init
        , view = view
        , update = update
        , subscriptions = \_ -> Ports.fromBridge FromBridge
        , onUrlRequest = UrlRequested
        , onUrlChange = UrlChanged
        }


init : D.Value -> Url -> Nav.Key -> ( Model, Cmd Msg )
init flags url key =
    let
        taxonomyRepo =
            taxonomyRepoOf flags
    in
    show (Route.fromUrl url)
        { key = key
        , page = Start
        , tabs = Dict.empty
        , nextId = 1
        , pending = Dict.empty
        , nextLocal = 1
        , dialog = Nothing
        , gitHub =
            { taxonomyRepo = taxonomyRepo

            -- kept by the bridge across a reload
            , user =
                D.decodeValue (D.field "gitHub" Answer.user) flags
                    |> Result.toMaybe
            , forks = Nothing
            , refs = Dict.empty
            , pulls = Nothing
            }
        , startForm = emptySourceForm taxonomyRepo "main"
        , editing = False
        , exportMenu = False
        , status = Nothing
        , error = Nothing
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        UrlRequested (Browser.Internal url) ->
            ( model, Nav.pushUrl model.key (Url.toString url) )

        UrlRequested (Browser.External href) ->
            ( model, Nav.load href )

        UrlChanged url ->
            show (Route.fromUrl url) model

        FromBridge value ->
            case Answer.read (D.map2 Tuple.pair (D.field "id" D.int) (D.field "tag" D.string)) value of
                Ok ( id, tag ) ->
                    case Dict.get id model.pending of
                        Just purpose ->
                            respond purpose tag value { model | pending = Dict.remove id model.pending }

                        Nothing ->
                            ( model, Cmd.none )

                Err why ->
                    ( { model | error = Just why }, Cmd.none )

        SourceInput place field value ->
            let
                f =
                    sourceForm place model
            in
            case gitHubLink value of
                Just (PullLink owner repo number) ->
                    -- a pasted link to a pull request opens it, or compares with it
                    setSourceForm place { f | open = Nothing } model
                        |> useSource place (Pull { owner = owner, repo = repo, number = number })

                Just (RepoLink owner repo ref) ->
                    -- a pasted link fills all three
                    setSourceForm place
                        { f
                            | owner = owner
                            , repo = repo
                            , ref = Maybe.withDefault (defaultBranchOf model.gitHub owner repo |> Maybe.withDefault f.ref) ref
                            , open = Nothing
                            , typed = False
                        }
                        model
                        |> loadRefs owner repo

                Nothing ->
                    ( setSourceForm place (setSourceField field value { f | open = Just field, typed = True, index = 0 }) model, Cmd.none )

        SourceFocus place field ->
            let
                f =
                    sourceForm place model
            in
            -- nothing is highlighted on entering, so Enter opens what the fields hold; typing or
            -- an arrow highlights a suggestion
            setSourceForm place { f | open = Just field, typed = False, index = -1 } model
                |> (case field of
                        RefField ->
                            loadRefs f.owner f.repo

                        _ ->
                            loadForks
                   )

        SourceBlur place ->
            let
                f =
                    sourceForm place model
            in
            ( setSourceForm place { f | open = Nothing } model, Cmd.none )

        SourceKey place field key ->
            let
                f =
                    sourceForm place model

                shown =
                    shownSuggestions model.gitHub f field

                n =
                    List.length shown
            in
            case key of
                "ArrowDown" ->
                    ( setSourceForm place { f | open = Just field, index = modBy (max 1 n) (f.index + 1) } model, Cmd.none )

                "ArrowUp" ->
                    ( setSourceForm place
                        { f
                            | open = Just field
                            , index =
                                if f.index <= 0 then
                                    n - 1

                                else
                                    f.index - 1
                        }
                        model
                    , Cmd.none
                    )

                "Escape" ->
                    ( setSourceForm place { f | open = Nothing } model, Cmd.none )

                "Enter" ->
                    case ( f.index >= 0, List.drop f.index shown |> List.head ) of
                        ( True, Just ( value, _ ) ) ->
                            update (SourcePick place field value) model

                        _ ->
                            update (SourceSubmit place) model

                _ ->
                    ( model, Cmd.none )

        SourcePick place field value ->
            let
                f =
                    setSourceField field value (sourceForm place model)

                -- an owner with one repository, such as a fork, fills it in, and a repository
                -- its default branch
                withRepo =
                    case ( field, sourceSuggestions model.gitHub { f | typed = False } RepoField ) of
                        ( OwnerField, [ ( repo, _ ) ] ) ->
                            { f | repo = repo }

                        _ ->
                            f

                withRef =
                    if field == RefField then
                        withRepo

                    else
                        { withRepo | ref = defaultBranchOf model.gitHub withRepo.owner withRepo.repo |> Maybe.withDefault withRepo.ref }
            in
            setSourceForm place { withRef | open = Nothing, typed = False, index = 0 } model
                |> loadRefs withRef.owner withRef.repo

        SourceSubmit place ->
            let
                f =
                    sourceForm place model

                g =
                    { owner = String.trim f.owner, repo = String.trim f.repo, ref = String.trim f.ref }
            in
            if g.owner == "" || g.repo == "" || g.ref == "" then
                case place of
                    CompareForm ->
                        editChanges (\c -> { c | compareError = Just "Fill in the owner, the repository and the ref to compare with." }) model

                    StartForm ->
                        ( { model | error = Just "Fill in the owner, the repository and the ref to open from GitHub." }, Cmd.none )

            else
                setSourceForm place { f | open = Nothing } model |> useSource place (GitHub g)

        SignOut ->
            send PSignOut Request.SignOut (setUser Nothing model)

        RefreshPull ->
            onCurrent (\db _ _ -> refreshPull db) model

        InDialog dialogMsg ->
            Dialog.update dialogMsg model

        CloseWorkspace db ->
            case ( Dict.get db model.tabs, workspaceIn db model ) of
                ( Just tab, Just ws ) ->
                    if ws.changes.unsaved > 0 then
                        ( showDialog (AboutTab db (CloseWorkspaceDialog { title = tab.title, changes = ws.changes.unsaved })) model, Cmd.none )

                    else
                        closeWorkspace db model

                _ ->
                    -- still loading, or failed to: nothing to lose
                    closeWorkspace db model

        OpenAgain db ->
            case Dict.get db model.tabs of
                Just tab ->
                    openTab tab.source tab.title tab.params (Request.From tab.source) model

                Nothing ->
                    ( model, Cmd.none )

        OpenBundled ->
            ( model, Nav.pushUrl model.key (tabUrl model Bundled) )

        PickFile ->
            ( model, File.Select.file [ ".yaml", ".yml", "application/yaml", "text/yaml" ] FilePicked )

        FilePicked file ->
            ( model, Task.perform (FileRead (File.name file)) (File.toString file) )

        FileRead name text ->
            let
                source =
                    Local model.nextLocal
            in
            openTab source
                (name ++ " (local)")
                defaultParams
                (Request.Text text)
                { model | nextLocal = model.nextLocal + 1 }
                |> andThen (\m -> ( m, Nav.pushUrl m.key (tabUrl m source) ))

        SearchChanged input ->
            searchUpdated (\box -> Search.typed box.pills input) model

        SearchKey key ->
            onCurrent
                (\_ _ ws m ->
                    let
                        shown =
                            visibleCompletions ws.list

                        move by =
                            editList (\l -> { l | completionIndex = modBy (max 1 (List.length shown)) (l.completionIndex + by) }) m
                    in
                    case key of
                        "ArrowDown" ->
                            move 1

                        "ArrowUp" ->
                            move -1

                        "Escape" ->
                            editList (\l -> { l | completions = [] }) m

                        "Backspace" ->
                            case Search.backspace ws.list.searchBox of
                                Just box ->
                                    searchUpdated (always box) m

                                Nothing ->
                                    ( m, Cmd.none )

                        _ ->
                            -- Enter and Tab take the highlighted completion
                            case List.drop ws.list.completionIndex shown |> List.head of
                                Just ( chosen, _ ) ->
                                    update (AcceptCompletion chosen) m

                                Nothing ->
                                    ( m, Cmd.none )
                )
                model

        AcceptCompletion chosen ->
            searchUpdated (\box -> Search.typed box.pills (Search.accept box.input chosen)) model

        RemovePill i ->
            searchUpdated (Search.remove i) model

        SearchFocused ->
            editList (\l -> { l | completions = blankOffer l.searchBox, completionIndex = 0 }) model

        CloseCompletions ->
            onCurrent (\db _ _ m -> ( m |> forget db isSearchSuggest |> setList db (\l -> { l | completions = [] }), Cmd.none )) model

        SuggestionsScrolled s ->
            moreSuggestions ForPicker s model

        ListScrolled s ->
            if s.top + s.client >= s.height - 300 then
                loadMore model

            else
                ( model, Cmd.none )

        Select name ->
            -- picking a schema shows it, so the Changes view closes
            setParams True (\p -> { p | selected = Just name, changes = False, compare = Nothing }) model

        Drill q name ->
            onCurrent
                (\db p _ m ->
                    setList db (\l -> { l | trail = l.trail ++ [ { label = Maybe.withDefault (searchLabel p.q) p.selected, q = p.q, selected = p.selected } ] }) m
                        |> setParams True (\x -> { x | q = q, selected = Just name })
                )
                model

        SearchFor q ->
            setParams True (\p -> { p | q = q, selected = Nothing }) model

        GoCrumb i ->
            onCurrent
                (\db _ ws m ->
                    case List.drop i ws.list.trail of
                        crumb :: _ ->
                            setList db (\l -> { l | trail = List.take i l.trail }) m
                                |> setParams True (\p -> { p | q = crumb.q, selected = crumb.selected })

                        [] ->
                            ( m, Cmd.none )
                )
                model

        SetTab tab ->
            setParams False (\p -> { p | tab = tab }) model

        ToggleListMembers path ->
            onCurrent
                (\db _ ws m ->
                    let
                        name =
                            List.reverse path |> List.head |> Maybe.withDefault ""
                    in
                    if Set.member path ws.list.open then
                        ( setList db (\l -> { l | open = Set.remove path l.open }) m, Cmd.none )

                    else
                        setList db (\l -> { l | open = Set.insert path l.open }) m
                            |> (if Dict.member name ws.list.members then
                                    \opened -> ( opened, Cmd.none )

                                else
                                    query (PListMembers name) db (Query.Members name)
                               )
                )
                model

        ToggleUsers name ->
            onCurrent
                (\db _ ws m ->
                    let
                        usedBy =
                            Maybe.map .usedBy ws.schema |> Maybe.withDefault emptyUsedBy

                        open change =
                            setSchema db (\s -> { s | usedBy = { usedBy | open = change name usedBy.open } }) m
                    in
                    if Set.member name usedBy.open then
                        ( open Set.remove, Cmd.none )

                    else if Dict.member name usedBy.users then
                        ( open Set.insert, Cmd.none )

                    else
                        open Set.insert |> query (PUsers name) db (Query.Users name)
                )
                model

        FocusSearch ->
            ( model, Task.attempt (\_ -> Ignored) (Dom.focus "search") )

        Ignored ->
            ( model, Cmd.none )

        OpenLevel ->
            onExample (\e -> { e | depth = e.depth + 1 }) model

        OpenExampleAt path ->
            onExample (\e -> { e | opened = path :: e.opened }) model

        ToggleFold i ->
            editSchema
                (\s ->
                    let
                        definition =
                            s.definition

                        toggle =
                            if Set.member i definition.unfolded then
                                Set.remove

                            else
                                Set.insert
                    in
                    { s | definition = { definition | unfolded = toggle i definition.unfolded } }
                )
                model

        DeliverDefinition how ->
            onCurrent
                (\db p _ ->
                    send (PDeliver (delivered how ++ " the definition."))
                        (Request.About db (Request.DeliverDefinition how (Maybe.withDefault "" p.selected)))
                )
                model

        Shuffle ->
            ( model, Random.generate NewSeed (Random.int 2 999999) )

        NewSeed seed ->
            setParams False (\p -> { p | seed = seed }) model

        Deliver how ->
            onCurrent
                (\db p _ m ->
                    send (PDeliver (delivered how ++ " the whole example."))
                        (Request.About db (Request.DeliverExample how { schema = Maybe.withDefault "" p.selected, seed = p.seed }))
                        { m | status = Just "Generating the whole example…" }
                )
                model

        ExportYaml form ->
            onCurrent
                (\db _ _ m ->
                    send (PDeliver "Exported the taxonomy.")
                        (Request.About db (Request.Export form))
                        { m | exportMenu = False }
                )
                model

        ToggleExportMenu ->
            ( { model | exportMenu = not model.exportMenu }, Cmd.none )

        DismissError ->
            ( { model | error = Nothing }, Cmd.none )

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

        CancelConstraint ->
            editSchema (\s -> { s | constraintForm = Nothing }) model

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

        ClosePicker ->
            editSchema (\s -> { s | picker = Nothing }) model

        ShowChanges shown ->
            setParams True (\p -> { p | changes = shown, compare = Nothing }) model

        ShowEdits shown ->
            editChanges (\c -> { c | showEdits = shown }) model

        ChooseCompare choice ->
            case choice of
                CompareSource ->
                    compareWith Nothing model

                CompareWith other ->
                    compareWith (Just other) model

                CompareOther ->
                    -- the fields start on what it is compared with, when that is on GitHub
                    onCurrent
                        (\db p _ m ->
                            ( setChanges db
                                (\c ->
                                    let
                                        f =
                                            c.compareForm
                                    in
                                    { c
                                        | compareOther = True
                                        , compareError = Nothing
                                        , compareForm =
                                            case p.compare of
                                                Just (GitHub g) ->
                                                    { f | owner = g.owner, repo = g.repo, ref = g.ref }

                                                _ ->
                                                    f
                                    }
                                )
                                m
                            , Cmd.none
                            )
                        )
                        model

        ToggleCompared i ->
            editChanges
                (\c ->
                    case c.compared of
                        Just { changes } ->
                            { c
                                | unticked =
                                    if List.member i c.unticked then
                                        -- ticking an edit ticks the edits it needs
                                        List.filter (\j -> not (List.member j (forEdit i changes.needs))) c.unticked

                                    else
                                        -- unticking it unticks the edits that need it
                                        Set.toList (Set.fromList (c.unticked ++ forEdit i changes.neededBy))
                            }

                        Nothing ->
                            c
                )
                model

        BringIn ->
            onCurrent
                (\db _ ws m ->
                    case ws.changes.compared of
                        Just c ->
                            ask db
                                (PApply AfterBringIn)
                                (Request.BringIn { from = c.with, dropped = ws.changes.unticked, expected = List.length c.changes.edits })
                                m

                        Nothing ->
                            ( m, Cmd.none )
                )
                model

        AskRevert i ->
            editChanges
                (\c ->
                    { c
                        | confirmRevert = Maybe.map (\own -> forEdit i own.neededBy) c.own
                        , error = Nothing
                    }
                )
                model

        CancelRevert ->
            editChanges (\c -> { c | confirmRevert = Nothing }) model

        ConfirmRevert ->
            onCurrent
                (\db _ ws m ->
                    case ( ws.changes.confirmRevert, ws.changes.own ) of
                        ( Just indexes, Just own ) ->
                            ask db
                                (PApply AfterRevert)
                                (Request.Revert { indexes = indexes, expected = List.length own.edits })
                                m

                        _ ->
                            ( m, Cmd.none )
                )
                model

        CopyLog log ->
            send (PDeliver "Copied the change log.") (Request.Copy (changeLogMarkdown log)) model


{-| What a source form names, opened or compared with. One that is open already is shown where
it was left. -}
useSource : FormPlace -> Source -> Model -> ( Model, Cmd Msg )
useSource place source model =
    case place of
        StartForm ->
            ( { model | error = Nothing }, Nav.pushUrl model.key (tabUrl model source) )

        CompareForm ->
            compareWith (Just source) model


compareWith : Maybe Source -> Model -> ( Model, Cmd Msg )
compareWith other model =
    editChanges (\c -> { c | compareOther = False, compareError = Nothing }) model
        |> andThen (setParams True (\p -> { p | compare = other }))


delivered : Request.Delivery -> String
delivered how =
    case how of
        Request.ToClipboard ->
            "Copied"

        Request.Download ->
            "Downloaded"


{-| Asks for the schema's example again, with a part of its state changed -}
onExample : (ExampleState -> ExampleState) -> Model -> ( Model, Cmd Msg )
onExample f =
    onCurrent
        (\db p ws model ->
            case ws.schema of
                Just page ->
                    loadExample db p.seed (f page.example) model

                Nothing ->
                    ( model, Cmd.none )
        )


{-| Opens or changes the picker, and asks for what it suggests -}
pick : Picker -> Model -> ( Model, Cmd Msg )
pick picker =
    onHeader
        (\db _ header model ->
            setSchema db (\s -> { s | picker = Just picker }) model
                |> suggest ForPicker db header.kind picker.relation header.name picker.text
        )
