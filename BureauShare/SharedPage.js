// Run by Safari in the page being shared, before the share sheet opens.
var SharedPage = function () {};
SharedPage.prototype = {
    run: function (args) {
        args.completionFunction({
            title: document.title,
            url: document.URL,
            selection: String(window.getSelection ? window.getSelection() : "").slice(0, 200000)
        });
    }
};
var ExtensionPreprocessingJS = new SharedPage;
