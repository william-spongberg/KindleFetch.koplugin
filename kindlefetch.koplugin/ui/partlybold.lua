local TextBoxWidget = require("ui/widget/textboxwidget")

-- a TextBoxWidget's text with only bold in bold, or all of it plain on KOReader v2023.10, which can't do that
return function(before, bold, after)
    if not TextBoxWidget.PTF_HEADER then
        return before .. bold .. after
    end
    return TextBoxWidget.PTF_HEADER
        .. before
        .. TextBoxWidget.PTF_BOLD_START
        .. bold
        .. TextBoxWidget.PTF_BOLD_END
        .. after
end
