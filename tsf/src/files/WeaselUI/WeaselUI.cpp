#include "WeaselPanel.h"
#include <WeaselUI.h>

namespace weasel {
// ----------------------------------------------------------------------------
class UIImpl {
 public:
  WeaselPanel panel;
  UIImpl(UI& ui) : panel(ui) {}
  ~UIImpl() {}
  bool IsShown() const {
    return panel.IsWindow() && ::IsWindowVisible(panel.hwnd());
  }
  void Refresh() {
    if (!panel.IsWindow())
      return;
    panel.Refresh();
  }
  void RepositionPreview() {
    if (panel.IsWindow())
      panel.RepositionPreview();
  }
  void Show() {
    if (!panel.IsWindow())
      return;
    panel.ShowWindow(SW_SHOWNA);
  }
  void Hide() {
    if (!panel.IsWindow())
      return;
    panel.ShowWindow(SW_HIDE);
  }
  void ShowWithTimeout(size_t millisec) { panel.ShowWithTimeout(millisec); }
  bool IsCountingDown() const { return panel.IsCountingDown(); }
};
// ----------------------------------------------------------------------------
BOOL UI::IsCountingDown() const {
  return pimpl_ && pimpl_->panel.IsCountingDown();
};

UI::UI() : pimpl_(nullptr), in_server_(false) {}

UI::~UI() {
  if (pimpl_)
    Destroy(true);
}
BOOL UI::IsShown() const {
  return pimpl_ && pimpl_->IsShown();
}
void UI::UpdateInputPosition(RECT const& rc) {
  if (pimpl_ && pimpl_->panel.IsWindow()) {
    pimpl_->panel.MoveTo(rc);
  }
}
namespace {
// 原自然码式双层提示行（2026-12-20；2027-01-01 修正）：
//   上行 = 已确认的缓冲文字 + 目标整句 / 编辑预览（\x01 注释）+ 光标下划线
//   下行 = 当前编码 + 候选（编码写到首个候选的 label 前）
// 候选只按编码产生；目标整句不进候选行，固定在首个候选的 \x01 注释里，
// 候选高亮变化时上行目标保持不变；编辑态（多个候选都带 \x01）才随高亮预览。
// Rime 的 preedit 中，HIGHLIGHTED 范围之前是已确认的缓冲，之后是活动编码；
// 光标在中间（切码修改中）时不动 preedit，保留 Rime 原样显示。
void ApplyZrmBufferDisplay(Context& ctx) {
  std::wstring raw = ctx.preedit.str;

  std::wstring t = raw;
  while (!t.empty() && t.back() == L' ')
    t.pop_back();
  if (t.empty())
    return;
  // Rime 的 soft_cursor 会把 U+2038 (‸) 插在光标处。只有光标在末尾（正常预览）才
  // 改成缓冲行；光标在中间（切码修改中）时保留 Rime 原样显示。
  size_t caret_at = t.find(L'\u2038');
  bool caret_mid = false;
  if (caret_at != std::wstring::npos) {
    if (caret_at + 1 != t.size())
      caret_mid = true;
    t.erase(caret_at, 1);
  }
  int sel_start = -1;
  for (const auto& attr : ctx.preedit.attributes) {
    if (attr.type == HIGHLIGHTED) {
      sel_start = attr.range.start;
      break;
    }
  }
  int split = static_cast<int>(t.size());
  if (sel_start >= 0 && sel_start <= split)
    split = sel_start;
  else {
    while (split > 0) {
      wchar_t c = t[split - 1];
      if ((c >= L'a' && c <= L'z') || (c >= L'A' && c <= L'Z') ||
          (c >= L'0' && c <= L'9') || c == L'/' || c == L'\'')
        --split;
      else
        break;
    }
  }
  std::wstring prefix = t.substr(0, split);
  std::wstring code = t.substr(split);
  int hi = ctx.cinfo.highlighted;
  if (hi < 0 || hi >= static_cast<int>(ctx.cinfo.candies.size()))
    hi = 0;
  if (ctx.cinfo.candies.empty()) {
    // 无候选（比如英文词）：上行留空（只剩光标），下行照常显示编码。
    // 占位的空候选只存在于客户端 UI 副本，不影响 server 的候选与回车原样上屏。
    ctx.cinfo.candies.push_back(Text(L""));
    ctx.cinfo.comments.push_back(Text(L""));
    ctx.cinfo.labels.push_back(Text(L""));
    ctx.cinfo.highlighted = 0;
  }
  std::wstring preview = prefix;
  bool cursor_embedded = false;
  int underline_start = -1;
  int underline_end = -1;
  if (!ctx.cinfo.candies.empty()) {
    // 2026-12-31：缓冲行编辑候选用注释以 \x01 开头保存“替换后的完整预览文字”，
    // 候选本体只显示短词；上行预览使用注释里的完整句子。
    // 2027-01-01：普通目标整句也放在首个候选的 \x01 注释里；候选行只显示编码候选。
    // 只有当多个候选都带 \x01（编辑候选页）时才跟随高亮显示替换预览。
    auto has_preview = [&](size_t idx) {
      return idx < ctx.cinfo.comments.size() &&
             !ctx.cinfo.comments[idx].str.empty() &&
             ctx.cinfo.comments[idx].str[0] == L'\x01';
    };
    bool fixed_target = false;
    if (has_preview(0)) {
      bool multi_preview = false;
      for (size_t i = 1; i < ctx.cinfo.comments.size(); ++i) {
        if (has_preview(i)) { multi_preview = true; break; }
      }
      if (!multi_preview) {
        fixed_target = true;
      }
    }
    if (!fixed_target) {
      if (has_preview((size_t)hi))
        preview += ctx.cinfo.comments[hi].str.substr(1);
      else
        preview += ctx.cinfo.candies[hi].str;
    } else {
      // 2027-01-02：目标注释可带 （整行绝对文本）、（光标位置）、（当前词编码）。
      // 光标在缓冲行内时把 _ 画在光标处；下方左侧编码切换为当前词编码。
      std::wstring target = ctx.cinfo.comments[0].str.substr(1);
      if (!target.empty() && target[0] == L'\x04') {
        preview.clear();
        target.erase(0, 1);
      }
      size_t cpos = target.find(L'\x03');
      if (cpos != std::wstring::npos) {
        std::wstring ccode = target.substr(cpos + 1);
        if (!ccode.empty()) code = ccode;
        target.erase(cpos);
      }
      // 2027-01-02：\x06/\x07 标记当前单字/双字范围，只画下划线，不在文字中插入空格/占位符。
      std::wstring clean;
      clean.reserve(target.size());
      int ul_s = -1, ul_e = -1;
      for (wchar_t ch : target) {
        if (ch == L'\x06') {
          ul_s = static_cast<int>(clean.size());
        } else if (ch == L'\x07') {
          if (ul_s >= 0) ul_e = static_cast<int>(clean.size());
        } else if (ch != L'\x02') {
          clean.push_back(ch);
        }
      }
      int offset = static_cast<int>(preview.size());
      preview += clean;
      if (ul_s >= 0 && ul_e > ul_s) {
        underline_start = offset + ul_s;
        underline_end = offset + ul_e;
        cursor_embedded = true;  // 光标在字词上时不追加行尾 _
      }
      // 2027-01-02：整句候选 1 只截断显示（前 2 字 + .. + 后 2 字）；
      // 仅修改客户端 UI 显示副本，Rime 服务器候选/提交/学习仍是完整整句。
      if (!ctx.cinfo.candies.empty()) {
        std::wstring& c0 = ctx.cinfo.candies[0].str;
        if (c0.size() > 4)
          c0 = c0.substr(0, 2) + L".." + c0.substr(c0.size() - 2);
      }
    }
  }
  if (!cursor_embedded)
    preview += L"_";
  ctx.preedit.str = preview;
  ctx.preedit.attributes.clear();
  if (underline_start >= 0 && underline_end > underline_start) {
    ctx.preedit.attributes.push_back(
        TextAttribute(underline_start, underline_end, UNDERLINED));
  }
  if (!code.empty() && !ctx.cinfo.labels.empty()) {
    std::wstring code_disp = code;
    if (caret_mid) {
      size_t rel = caret_at >= (size_t)split ? caret_at - (size_t)split : 0;
      if (rel <= code_disp.size())
        code_disp.insert(rel, 1, L'\u2038');
    }
    ctx.cinfo.labels[0].str = code_disp + L"\x2502" + ctx.cinfo.labels[0].str;
  }
}
}  // namespace
void UI::Update(const Context& ctx, const Status& status) {
  if (ctx_ == ctx && status_ == status)
    return;
  ctx_ = ctx;
  status_ = status;
  if (style_.candidate_abbreviate_length > 0) {
    for (auto& c : ctx_.cinfo.candies) {
      if (c.str.length() > (size_t)style_.candidate_abbreviate_length) {
        c.str =
            c.str.substr(0, (size_t)style_.candidate_abbreviate_length - 1) +
            L"..." + c.str.substr(c.str.length() - 1);
      }
    }
  }
  // 2027-01-02：\x05 注释的隐藏候选只供 Rime 原生提交/学习，不在候选条显示。
  for (int i = (int)ctx_.cinfo.comments.size() - 1; i >= 0; --i) {
    const std::wstring& cm = ctx_.cinfo.comments[i].str;
    if (!cm.empty() && cm[0] == L'\x05') {
      if (i < (int)ctx_.cinfo.candies.size()) ctx_.cinfo.candies.erase(ctx_.cinfo.candies.begin() + i);
      ctx_.cinfo.comments.erase(ctx_.cinfo.comments.begin() + i);
      if (i < (int)ctx_.cinfo.labels.size()) ctx_.cinfo.labels.erase(ctx_.cinfo.labels.begin() + i);
      if (ctx_.cinfo.highlighted >= i) ctx_.cinfo.highlighted = i > 0 ? ctx_.cinfo.highlighted - 1 : 0;
    }
  }
  ApplyZrmBufferDisplay(ctx_);
  Refresh();
}
void UI::Refresh() {
  if (pimpl_) {
    pimpl_->Refresh();
  }
}
void UI::RepositionPreview() {
  if (pimpl_)
    pimpl_->RepositionPreview();
}
void UI::ShowWithTimeout(size_t millisec) {
  if (pimpl_) {
    pimpl_->ShowWithTimeout(millisec);
  }
}
void UI::Show() {
  if (pimpl_) {
    pimpl_->Show();
  }
}
void UI::Hide() {
  if (pimpl_) {
    pimpl_->Hide();
  }
}
void UI::Destroy(bool full) {
  if (pimpl_) {
    if (pimpl_->panel.IsWindow())
      pimpl_->panel.DestroyWindow();
    if (full) {
      // ensure window resources and shared devices are released
      pimpl_->panel.ReleaseAllResources();
      pimpl_.reset();
    }
  }
}
bool UI::Create(HWND parent, bool preview_mode) {
  if (pimpl_) {
    pimpl_->panel.SetPreviewMode(preview_mode);
    pimpl_->panel.Create(parent, preview_mode);
    return true;
  }
  pimpl_ = std::make_unique<UIImpl>(*this);
  if (!pimpl_)
    return false;
  return pimpl_->panel.Create(parent, preview_mode);
}
bool UI::GetIsReposition() {
  return pimpl_ && pimpl_->panel.GetIsReposition();
}

HWND UI::hwnd() {
  if (pimpl_ && pimpl_->panel.IsWindow())
    return pimpl_->panel.hwnd();
  return nullptr;
}
}  // namespace weasel
