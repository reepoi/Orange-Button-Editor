module Model exposing (..)

{-| What the app knows and what can happen to it: the types, their empty values, and the
functions that read and change one tab's part.
-}

import Browser
import Browser.Navigation as Nav
import Dict exposing (Dict)
import Edit exposing (Edit, Relation(..))
import File exposing (File)
import Json.Decode as D
import Query
import Request
import Route exposing (Params, Route(..), SchemaTab(..), Source(..))
import Search
import Set exposing (Set)
import Taxonomy as T
import Time
import Url exposing (Url)


{-| Everything the app knows. What a tab shows and holds is in the tab, never here, so tabs
cannot mix. -}
type alias Model =
    { key : Nav.Key
    , page : Page

    -- by database name, which is also the tabs' order
    , tabs : Dict String Tab
    , nextId : Int
    , pending : Dict Int Purpose
    , nextLocal : Int
    , dialog : Maybe Dialog
    , gitHub : GitHubInfo
    , startForm : SourceForm
    , editing : Bool
    , exportMenu : Bool
    , status : Maybe String
    , error : Maybe String
    }


{-| What is on screen: the start screen, or the tab of a database -}
type Page
    = Start
    | OnTab String


{-| A tab: a taxonomy file from one source, and where the person is in it. The params are the
URL's while the tab is on screen, and are kept while it is not, so it returns to where it
was left (design doc, Workspaces). -}
type alias Tab =
    { source : Source
    , title : String
    , params : Params
    , file : TabFile
    }


{-| Each tab loads its own file, so one never waits for another -}
type TabFile
    = Loading
    | CouldNotOpen String
    | Open Workspace


{-| An open file: what is known of it as a whole, and one part for each panel -}
type alias Workspace =
    { saved : SavedState
    , history : { undo : Int, redo : Int }
    , problems : Dict String (List T.Problem)
    , overview : Maybe Overview
    , list : ListPage

    -- the schema the params select
    , schema : Maybe SchemaPage
    , changes : ChangesPage
    }


{-| Where the file is on GitHub: the commit it was opened from or last saved as, the branch it
is on and the pull request it is of -}
type alias SavedState =
    { origin : Maybe { commit : String, path : String }
    , branch : Maybe { repo : String, branch : String }
    , pull : Maybe PullInfo
    , baseUnreadable : Bool
    }


{-| Who is signed in, and what GitHub said about the taxonomy repository, each asked for once -}
type alias GitHubInfo =
    { taxonomyRepo : String

    -- whether this build can sign in with GitHub, or only with a pasted token
    , signIn : Bool
    , user : Maybe { login : String, name : String }
    , forks : Maybe (List Fork)
    , refs : Dict String { branches : List String, tags : List String }
    , pulls : Maybe (Result String (List PullSummary))
    }


{-| A pull request, as its bar shows it (design doc, GitHub integration, Pull requests).
mergeable is Nothing while GitHub is still working it out. canMerge is whether the person
signed in can push to the repository, which merging needs. -}
type alias PullInfo =
    { repo : String
    , number : Int
    , title : String
    , url : String
    , author : String
    , state : String
    , mergeable : Maybe Bool
    , mergeableState : String
    , canMerge : Bool
    , baseRef : String
    , headRepo : String
    , headRef : String
    , headSha : String
    }


pullInfoDecoder : D.Decoder PullInfo
pullInfoDecoder =
    D.succeed PullInfo
        |> andMap (D.field "repo" D.string)
        |> andMap (D.field "number" D.int)
        |> andMap (D.field "title" D.string)
        |> andMap (D.field "url" D.string)
        |> andMap (D.field "author" D.string)
        |> andMap (D.field "state" D.string)
        |> andMap (D.field "mergeable" (D.nullable D.bool))
        |> andMap (D.field "mergeableState" D.string)
        |> andMap (D.field "canMerge" D.bool)
        |> andMap (D.field "baseRef" D.string)
        |> andMap (D.field "headRepo" D.string)
        |> andMap (D.field "headRef" D.string)
        |> andMap (D.field "headSha" D.string)


andMap : D.Decoder a -> D.Decoder (a -> b) -> D.Decoder b
andMap =
    D.map2 (|>)


{-| An open pull request of the taxonomy repository, as the start screen lists it -}
type alias PullSummary =
    { number : Int, title : String, author : String, head : String, draft : Bool }


{-| A workspace's changes since it was opened (design doc, Diff): the edits, for
each the indexes of the edits it needs and of those that need it, directly or not and itself
among them, and the change log -}
type alias Changes =
    { edits : List D.Value
    , needs : List (List Int)
    , neededBy : List (List Int)
    , log : List String
    }


{-| The choices of the Changes view's Compare with -}
type CompareChoice
    = CompareSource
    | CompareWith Source
    | CompareOther


{-| What a pending request is for. A response whose request is no longer pending (the user
moved on) is dropped. A request about a tab names it, and its answer goes to that tab, on
screen or not: nothing in an answer depends on what is on screen when it comes.
-}
type Purpose
    = InTab String TabPurpose
    | PClose
      -- what to say once it is done
    | PDeliver String
    | PSignIn
    | PGitHubSignIn
    | PSignOut
    | PForks
    | PRefs String
    | PPulls


type TabPurpose
    = POpen
    | PListCount
    | PListPage
    | PListRefresh
    | PListMembers String
    | POverview
    | PHeader
    | PReferences
    | PPrimitives
    | PEnumConsts
    | PUsers String
    | PExample
    | PDefinition
    | PApply After
    | PChanges
    | PCompare Source
    | PSuggest SuggestFor
    | PSuggestMore SuggestFor
    | PDialogUsers
    | PSave { onto : Bool }
    | POpenPull
    | PPull
    | PPullAction
    | PRename


{-| What the overview counts: each schema's kind by name, so the warnings can be told by kind
too, and how many are deprecated -}
type alias Overview =
    { kinds : Dict String String
    , deprecated : Int
    }


{-| What to do once an edit is applied, or where to show why it was not. The ones made in a
schema's own fields and forms name the schema, which may have been left since. -}
type After
    = AfterDraft String String
    | AfterNewEnumConst String String
    | AfterPicker String
    | AfterConstraint String
    | AfterRename String
    | AfterDelete
    | AfterCreate String
    | AfterPlain
    | AfterRevert
    | AfterBringIn


type SuggestFor
    = ForPicker
    | ForNew
    | ForSearch String


{-| A field being edited. Its text is kept until the edit is applied; a rejected edit keeps
it, with the error, until the user fixes or reverts it. -}
type alias Draft =
    { text : String
    , error : Maybe String
    }


type Field
    = FDescription
    | FUsageTips
    | FEnumConstTitle String String
    | FEnumConstDescription String String
    | FNewConst String
    | FNewTitle String
    | FNewDescription String
    | FPattern String


fieldKey : Field -> String
fieldKey field =
    case field of
        FDescription ->
            "description"

        FUsageTips ->
            "usage_tips"

        FEnumConstTitle f c ->
            "enum-const-title " ++ f ++ " " ++ c

        FEnumConstDescription f c ->
            "enum-const-description " ++ f ++ " " ++ c

        FNewConst f ->
            "new-const " ++ f

        FNewTitle f ->
            "new-title " ++ f

        FNewDescription f ->
            "new-description " ++ f

        FPattern prop ->
            "pattern " ++ prop


{-| Choosing a schema to refer to: only kinds allowed_reference permits are offered -}
type alias Picker =
    { relation : Relation
    , text : String
    , suggestions : List ( String, String )
    , next : Maybe SuggestCursor
    , error : Maybe String
    }


{-| Where the next page of suggestions starts: the (later, name) the last one ended with.
Nothing when there are no more, or while the next page loads. -}
type alias SuggestCursor =
    ( Int, String )


{-| Adding a constraint to one of an item type's own enumeration constants -}
type alias ConstraintForm =
    { field : String
    , const : String
    , prop : String
    , format : Maybe String
    , pattern : String
    , error : Maybe String
    }


{-| The open dialog, and how sending what it asks for is going -}
type alias Dialog =
    { body : DialogBody, progress : Progress }


{-| All but signing in are about a tab, and act on that one whichever is on screen -}
type DialogBody
    = SignInDialog { token : String, andThen : Maybe DialogMsg }
    | AboutTab String TabDialog


type TabDialog
    = RenameDialog { name : String, kind : String, text : String, users : Maybe (List T.User) }
    | DeleteDialog { name : String, users : Maybe (List T.User) }
    | NewDialog NewSchema
    | CloseWorkspaceDialog { title : String, changes : Int }
    | SaveDialog SaveForm
    | SavedDialog { repo : String, branch : String, url : String, message : String, theirs : Int }
    | PullDialog { title : String }
    | ReviewDialog { review : Request.Review, body : String }
    | MergeDialog


{-| How sending a dialog's form is going: to GitHub, or an edit to the workspace, which is
too quick to show as Sending -}
type Progress
    = NotSent
    | Sending
    | Refused String


{-| Saving a workspace to GitHub: a commit on the branch it is on (onto), or on a new branch
(design doc, GitHub integration, Saving). No pull request is opened; that is a step of its
own. -}
type alias SaveForm =
    { onto : Bool
    , branch : String
    , message : String
    }


{-| A GitHub source as the start screen and Compare with take it: owner, repository and ref,
each with a dropdown of suggestions while it has the focus. typed is False until the person
types, so a field shows every suggestion when it is entered, not only the one it holds. -}
type alias SourceForm =
    { owner : String
    , repo : String
    , ref : String
    , open : Maybe SourceField
    , typed : Bool
    , index : Int
    }


{-| Which source form a message is about: the start screen's, which opens what it names, or
Compare with's in the tab on screen, which compares with it -}
type FormPlace
    = StartForm
    | CompareForm


type SourceField
    = OwnerField
    | RepoField
    | RefField


{-| A fork of the taxonomy repository, from GitHub's list of its forks -}
type alias Fork =
    { owner : String, repo : String, defaultBranch : String }


type alias NewSchema =
    { kind : String
    , name : String
    , children : List String
    , query : String
    , suggestions : List ( String, String )
    , next : Maybe SuggestCursor
    , itemsAre : Relation

    -- an item type's first primitive, which it needs unless it composes another
    , primitive : Maybe String
    }


type alias Crumb =
    { label : String
    , q : String
    , selected : Maybe String
    }


{-| The left panel: the search, the rows it found, and the objects and arrays opened in them,
by path from a row -}
type alias ListPage =
    { searchBox : Search.Box
    , completions : List ( String, String )
    , completionIndex : Int
    , trail : List Crumb

    -- what the rows answer
    , search : Query.Search
    , rows : List T.ListRow
    , count : Maybe Int
    , state : ListState
    , open : Set (List String)
    , members : Dict String (List T.ListRow)
    }


{-| What the rows are waiting for. Those on screen stay until the answer comes: a new search's
first page, the next page, or the same rows again after an edit. -}
type ListState
    = Ready
    | Replacing
    | Extending
    | Refreshing
    | ListFailed String


{-| The right panel's schema. Selecting another makes a new one, so no draft, form or answer
of one schema is left for the next. -}
type alias SchemaPage =
    { name : String
    , header : Header
    , references : List T.Reference
    , primitives : List T.Primitive
    , enumConsts : List T.EnumConst
    , usedBy : UsedByState
    , example : ExampleState
    , definition : DefinitionState
    , drafts : Dict String Draft

    -- drafts whose edit went in, by key and text: they stay on screen until the schema has
    -- reloaded with them, so the old value never shows in between
    , settling : List ( String, String )
    , picker : Maybe Picker
    , constraintForm : Maybe ConstraintForm

    -- per primitive, whether enumeration or another format was chosen while it has no constant
    , enumerationChosen : Dict String Bool
    }


type Header
    = Asking
    | NoSuchSchema
    | Found T.Header


{-| The Changes view: the workspace's own changes since it was opened, and what it is compared
with -}
type alias ChangesPage =
    { own : Maybe Changes
    , changed : List String
    , unsaved : Int
    , error : Maybe String
    , confirmRevert : Maybe (List Int)
    , showEdits : Bool
    , compared : Maybe { with : Source, changes : Changes }
    , compareError : Maybe String
    , unticked : List Int
    , compareOther : Bool
    , compareForm : SourceForm
    }


type alias UsedByState =
    { root : Maybe String
    , users : Dict String (List T.User)
    , open : Set String
    }


type alias ExampleState =
    { for : Maybe ( String, Int, Int )
    , depth : Int
    , opened : List (List String)
    , value : Maybe T.Json
    , collapsed : Dict (List String) String
    , error : Maybe String
    }


{-| The OpenAPI tab: the selected schema as the file writes it, with the elements it refers
to resolved in place, as lines of code and comment
-}
type alias DefinitionState =
    { for : Maybe String
    , lines : List DefinitionLine
    , error : Maybe String

    -- the long descriptions opened, by line: the others are folded to one line
    , unfolded : Set Int
    }


type alias DefinitionLine =
    { code : String, comment : String, link : Maybe LineLink }


{-| A member's key drills into it as a member of its object; a $ref goes to its schema
-}
type LineLink
    = DrillIn String
    | GoTo String


emptyUsedBy : UsedByState
emptyUsedBy =
    { root = Nothing, users = Dict.empty, open = Set.empty }


emptyExample : ExampleState
emptyExample =
    { for = Nothing, depth = 2, opened = [], value = Nothing, collapsed = Dict.empty, error = Nothing }


emptyDefinition : DefinitionState
emptyDefinition =
    { for = Nothing, lines = [], error = Nothing, unfolded = Set.empty }


taxonomyRepoOf : D.Value -> String
taxonomyRepoOf flags =
    D.decodeValue (D.field "taxonomyRepo" D.string) flags |> Result.withDefault "reepoi/Orange-Button-Taxonomy"


defaultParams : Params
defaultParams =
    { q = "", selected = Nothing, tab = Details, seed = 1, changes = False, compare = Nothing }


emptySourceForm : String -> String -> SourceForm
emptySourceForm taxonomyRepo ref =
    case String.split "/" taxonomyRepo of
        [ owner, repo ] ->
            { owner = owner, repo = repo, ref = ref, open = Nothing, typed = False, index = 0 }

        _ ->
            { owner = "", repo = "", ref = ref, open = Nothing, typed = False, index = 0 }


emptyList : ListPage
emptyList =
    { searchBox = { pills = [], input = "" }
    , completions = []
    , completionIndex = 0
    , trail = []
    , search = { filters = [], problems = [], changed = [] }
    , rows = []
    , count = Nothing
    , state = Ready
    , open = Set.empty
    , members = Dict.empty
    }


schemaPage : String -> SchemaPage
schemaPage name =
    { name = name
    , header = Asking
    , references = []
    , primitives = []
    , enumConsts = []
    , usedBy = emptyUsedBy
    , example = emptyExample
    , definition = emptyDefinition
    , drafts = Dict.empty
    , settling = []
    , picker = Nothing
    , constraintForm = Nothing
    , enumerationChosen = Dict.empty
    }


emptyChanges : String -> ChangesPage
emptyChanges taxonomyRepo =
    { own = Nothing
    , changed = []
    , unsaved = 0
    , error = Nothing
    , confirmRevert = Nothing
    , showEdits = False
    , compared = Nothing
    , compareError = Nothing
    , unticked = []
    , compareOther = False
    , compareForm = emptySourceForm taxonomyRepo ""
    }


{-| The tab on screen -}
currentTab : Model -> Maybe ( String, Tab )
currentTab model =
    case model.page of
        OnTab db ->
            Dict.get db model.tabs |> Maybe.map (Tuple.pair db)

        Start ->
            Nothing


currentWorkspace : Model -> Maybe Workspace
currentWorkspace model =
    currentTab model |> Maybe.andThen (Tuple.second >> workspaceOf)


{-| The schema on screen -}
currentSchema : Model -> Maybe SchemaPage
currentSchema model =
    currentWorkspace model |> Maybe.andThen .schema


workspaceOf : Tab -> Maybe Workspace
workspaceOf tab =
    case tab.file of
        Open ws ->
            Just ws

        _ ->
            Nothing


workspaceIn : String -> Model -> Maybe Workspace
workspaceIn db model =
    Dict.get db model.tabs |> Maybe.andThen workspaceOf


headerOf : SchemaPage -> Maybe T.Header
headerOf page =
    case page.header of
        Found header ->
            Just header

        _ ->
            Nothing


{-| Does something with the open workspace on screen, given its database and params -}
onCurrent : (String -> Params -> Workspace -> Model -> ( Model, Cmd Msg )) -> Model -> ( Model, Cmd Msg )
onCurrent f model =
    case currentTab model of
        Just ( db, tab ) ->
            case tab.file of
                Open ws ->
                    f db tab.params ws model

                _ ->
                    ( model, Cmd.none )

        Nothing ->
            ( model, Cmd.none )


{-| The same, with the schema shown and its header, once that has loaded -}
onHeader : (String -> SchemaPage -> T.Header -> Model -> ( Model, Cmd Msg )) -> Model -> ( Model, Cmd Msg )
onHeader f =
    onCurrent
        (\db _ ws model ->
            case ws.schema |> Maybe.andThen (\page -> headerOf page |> Maybe.map (Tuple.pair page)) of
                Just ( page, header ) ->
                    f db page header model

                Nothing ->
                    ( model, Cmd.none )
        )


setTab : String -> (Tab -> Tab) -> Model -> Model
setTab db f model =
    { model | tabs = Dict.update db (Maybe.map f) model.tabs }


setWorkspace : String -> (Workspace -> Workspace) -> Model -> Model
setWorkspace db f =
    setTab db
        (\tab ->
            case tab.file of
                Open ws ->
                    { tab | file = Open (f ws) }

                _ ->
                    tab
        )


setList : String -> (ListPage -> ListPage) -> Model -> Model
setList db f =
    setWorkspace db (\ws -> { ws | list = f ws.list })


setSchema : String -> (SchemaPage -> SchemaPage) -> Model -> Model
setSchema db f =
    setWorkspace db (\ws -> { ws | schema = Maybe.map f ws.schema })


setChanges : String -> (ChangesPage -> ChangesPage) -> Model -> Model
setChanges db f =
    setWorkspace db (\ws -> { ws | changes = f ws.changes })


setSaved : String -> (SavedState -> SavedState) -> Model -> Model
setSaved db f =
    setWorkspace db (\ws -> { ws | saved = f ws.saved })


{-| The setters for what is on screen, as a message's whole effect -}
editList : (ListPage -> ListPage) -> Model -> ( Model, Cmd Msg )
editList f =
    onCurrent (\db _ _ model -> ( setList db f model, Cmd.none ))


editSchema : (SchemaPage -> SchemaPage) -> Model -> ( Model, Cmd Msg )
editSchema f =
    onCurrent (\db _ _ model -> ( setSchema db f model, Cmd.none ))


editChanges : (ChangesPage -> ChangesPage) -> Model -> ( Model, Cmd Msg )
editChanges f =
    onCurrent (\db _ _ model -> ( setChanges db f model, Cmd.none ))


{-| The URL of a source's tab: where it was left, when it is open -}
tabUrl : Model -> Source -> String
tabUrl model source =
    Dict.get (Route.dbName source) model.tabs
        |> Maybe.map .params
        |> Maybe.withDefault defaultParams
        |> InWorkspace source
        |> Route.toString


sourceForm : FormPlace -> Model -> SourceForm
sourceForm place model =
    case ( place, currentWorkspace model ) of
        ( CompareForm, Just ws ) ->
            ws.changes.compareForm

        _ ->
            model.startForm


setSourceForm : FormPlace -> SourceForm -> Model -> Model
setSourceForm place f model =
    case ( place, model.page ) of
        ( CompareForm, OnTab db ) ->
            setChanges db (\c -> { c | compareForm = f }) model

        _ ->
            { model | startForm = f }


type alias Scroll =
    { top : Float, height : Float, client : Float }


type Msg
    = UrlRequested Browser.UrlRequest
    | UrlChanged Url
    | FromBridge D.Value
    | UserChanged D.Value
    | OpenBundled
    | PickFile
    | InDialog DialogMsg
    | InSourceForm FormPlace SourceFormMsg
    | InEditor EditorMsg
    | CloseWorkspace String
    | OpenAgain String
    | SignOut
    | RefreshPull
    | FilePicked File
    | FileRead String String
    | SearchChanged String
    | SearchKey String
    | AcceptCompletion String
    | RemovePill Int
    | CloseCompletions
    | ListScrolled Scroll
    | Select String
    | Drill String String
    | SearchFor String
    | GoCrumb Int
    | SetTab SchemaTab
    | ToggleUsers String
    | ToggleListMembers (List String)
    | SearchFocused
    | OpenLevel
    | OpenExampleAt (List String)
    | DeliverDefinition Request.Delivery
    | ToggleFold Int
    | FocusSearch
    | Ignored
    | Shuffle
    | NewSeed Int
    | Deliver Request.Delivery
    | ExportYaml Request.Form
    | ToggleExportMenu
    | DismissError
    | ShowChanges Bool
    | ShowEdits Bool
    | ChooseCompare CompareChoice
    | ToggleCompared Int
    | BringIn
    | AskRevert Int
    | ConfirmRevert
    | CancelRevert
    | CopyLog (List String)


{-| Filling in a source form, wherever it is (Update.SourceForm) -}
type SourceFormMsg
    = SourceInput SourceField String
    | SourceFocus SourceField
    | SourceBlur
    | SourceKey SourceField String
    | SourcePick SourceField String
    | SourceSubmit


{-| Editing the schema on screen, and Undo and Redo (Update.Editor) -}
type EditorMsg
    = ToggleEditing
    | DraftChanged Field String
    | CommitDraft Field
    | RevertDraft Field
    | ApplyEdit Edit
    | PickSchema String
    | AddFreeEnumConst String String
    | SetPrimitive Edit.Property
    | ChooseFormat String Bool (Maybe Edit.Property)
    | OpenConstraint String String String
    | ConstraintFormChanged ConstraintForm
    | SubmitConstraint
    | CancelConstraint
    | Undo
    | Redo
    | OpenPicker Relation
    | PickerText String
    | PickerScrolled Scroll
    | ClosePicker


{-| Opening the dialogs, and what one does while it is open (Update.Dialog) -}
type DialogMsg
    = OpenSignIn
    | SetToken String
    | SignIn
    | SignInWithGitHub
    | OpenSave
    | SaveFormAt Time.Posix
    | SetSaveOnto Bool
    | SetSaveBranch String
    | SetSaveMessage String
    | SaveToGitHub
    | OpenPullDialog String
    | SetPullTitle String
    | CreatePull
    | OpenReview Request.Review
    | SetReviewBody String
    | SubmitReview
    | OpenMerge
    | MergePull
    | OpenRename
    | OpenDelete
    | OpenNew
    | DialogText String
    | NewKind String
    | NewPrimitive String
    | NewQuery String
    | NewSuggestionsScrolled Scroll
    | NewItemsAre Relation
    | NewAddChild String
    | NewRemoveChild String
    | ConfirmDialog
    | CloseDialog


setDraft : Field -> Draft -> SchemaPage -> SchemaPage
setDraft field draft page =
    { page | drafts = Dict.insert (fieldKey field) draft page.drafts }


dropDraft : Field -> SchemaPage -> SchemaPage
dropDraft field page =
    { page | drafts = Dict.remove (fieldKey field) page.drafts }
