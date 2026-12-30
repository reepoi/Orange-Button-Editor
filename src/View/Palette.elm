module View.Palette exposing (..)

{-| Every colour the view uses, by name: a few greys from ink to white, one blue for links,
and a colour for each meaning (orange the current tab and changes, amber warnings, red
problems and removal). scripts/check_scales.mjs refuses a colour written anywhere else
(design doc, Visual design).
-}

import Element exposing (..)


{-| Text -}
ink : Color
ink =
    rgb255 31 35 40


{-| Text of quieter controls: tabs, the file tabs -}
inkSoft : Color
inkSoft =
    rgb255 60 64 67


{-| Secondary text: labels, counts, kinds -}
grey : Color
grey =
    rgb255 110 113 118


{-| What is there but not to be read first: disabled controls, dashes, separators -}
faint : Color
faint =
    rgb255 163 166 171


{-| Borders that must show: code, a field under the pointer, bars -}
lineStrong : Color
lineStrong =
    rgb255 208 212 217


{-| Rules under headers, borders of buttons and fields -}
line : Color
line =
    rgb255 225 228 232


{-| Rules between rows; the ground of pills and of a button under the pointer -}
hairline : Color
hairline =
    rgb255 241 242 244


{-| The ground of a row under the pointer, and of code -}
wash : Color
wash =
    rgb255 248 249 250


white : Color
white =
    rgb255 255 255 255


clear : Color
clear =
    rgba255 0 0 0 0


{-| Behind a dialog -}
scrim : Color
scrim =
    rgba 0 0 0 0.3


shadow : Color
shadow =
    rgba 0 0 0 0.15


linkBlue : Color
linkBlue =
    rgb255 21 101 192


linkHover : Color
linkHover =
    rgb255 13 71 161


{-| The current tab, and what has changed -}
orange : Color
orange =
    rgb255 222 110 20


orangeTint : Color
orangeTint =
    rgb255 253 236 220


{-| Warnings: the one colour they have -}
amber : Color
amber =
    rgb255 150 110 20


{-| Problems, and what removes -}
red : Color
red =
    rgb255 180 30 30


redTint : Color
redTint =
    rgb255 253 230 230


{-| A pull request's state, as GitHub colours it -}
openGreen : Color
openGreen =
    rgb255 26 127 55


mergedPurple : Color
mergedPurple =
    rgb255 130 80 223



-- Syntax colours, shared by the JSON and YAML views


schemaKeyColor : Color
schemaKeyColor =
    rgb255 21 101 192


primitiveKeyColor : Color
primitiveKeyColor =
    rgb255 120 60 0


keywordColor : Color
keywordColor =
    rgb255 17 99 41


stringColor : Color
stringColor =
    rgb255 10 48 105


literalColor : Color
literalColor =
    rgb255 123 31 162


commentColor : Color
commentColor =
    rgb255 110 119 129


cssColor : Color -> String
cssColor c =
    let
        rgba =
            toRgb c

        channel x =
            String.fromInt (round (x * 255))
    in
    "rgb(" ++ channel rgba.red ++ ", " ++ channel rgba.green ++ ", " ++ channel rgba.blue ++ ")"
