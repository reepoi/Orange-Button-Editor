module View.Fields exposing (Context, cellField, inPlaceField, textField)

{-| Text fields that show a value, or edit it in place.
-}

import Dict
import Element exposing (..)
import Element.Background as Background
import Element.Border as Border
import Element.Events as Events
import Element.Font as Font
import Element.Input as Input
import Fields exposing (fieldValue)
import Model exposing (..)
import View.Palette exposing (..)
import View.Parts exposing (button, clamped, onKey)


{-| What the right panel's views of a schema need: the schema, and whether it is being edited -}
type alias Context =
    { editing : Bool
    , page : SchemaPage
    }


{-| An input whose edit applies when it loses focus. A rejected edit keeps the text,
outlined, with the reason under it and a Revert button; Escape reverts too. -}
textField : Context -> Bool -> String -> Field -> Element Msg
textField ctx multiline label field =
    textFieldWith ctx
        multiline
        (if label == "" then
            Input.labelHidden "value"

         else
            Input.labelAbove [ Font.color grey, Font.size 12 ] (text label)
        )
        Nothing
        []
        field


{-| A field edited where its text is read: no label above it (screen readers have its name)
and a faint box, so Edit mode moves nothing (design doc, Visual design) -}
inPlaceField : Context -> String -> String -> List (Attribute Msg) -> Field -> Element Msg
inPlaceField ctx label hint attrs =
    textFieldWith ctx
        True
        (Input.labelHidden label)
        (Just (Input.placeholder [ Font.color grey ] (text hint)))
        ([ paddingXY 6 4, Border.color line, Border.rounded 4, focused [ Border.color linkBlue ] ] ++ attrs)


{-| A table cell edited in place: its text sits where the column's other text does, and its
box shows only on hover or focus, so a table of them still reads as a table (design doc,
Visual design) -}
cellField : Context -> String -> Field -> Element Msg
cellField ctx label field =
    el [ width fill, moveLeft 7 ]
        (textFieldWith ctx
            False
            (Input.labelHidden label)
            Nothing
            [ paddingXY 6 4
            , Border.color clear
            , Background.color clear
            , focused [ Border.color linkBlue, Background.color white ]
            , Border.rounded 4
            , mouseOver [ Border.color lineStrong ]
            ]
            field
        )


textFieldWith : Context -> Bool -> Input.Label Msg -> Maybe (Input.Placeholder Msg) -> List (Attribute Msg) -> Field -> Element Msg
textFieldWith ctx multiline labelEl placeholder extra field =
    let
        err =
            Dict.get (fieldKey field) ctx.page.drafts |> Maybe.andThen .error

        attrs =
            [ width fill, paddingXY 8 6, Events.onLoseFocus (InEditor (CommitDraft field)), onKey "Escape" (InEditor (RevertDraft field)) ]
                ++ extra
                ++ (case err of
                        Just _ ->
                            [ Border.color red, Border.width 2 ]

                        Nothing ->
                            []
                   )
    in
    column [ width fill, spacing 4 ]
        [ if multiline then
            Input.multiline attrs { onChange = InEditor << DraftChanged field, text = fieldValue ctx.page field, placeholder = placeholder, label = labelEl, spellcheck = True }

          else
            Input.text attrs { onChange = InEditor << DraftChanged field, text = fieldValue ctx.page field, placeholder = placeholder, label = labelEl }
        , case err of
            Just e ->
                -- Revert first, where it stays in reach however long the reason
                row [ spacing 8, Font.size 12, width fill ] [ el [ alignTop ] (button [] (InEditor (RevertDraft field)) "Revert"), clamped 3 [ Font.color red ] e ]

            Nothing ->
                none
        ]
