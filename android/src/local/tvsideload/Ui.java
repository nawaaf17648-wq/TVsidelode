package local.tvsideload;

import android.content.Context;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.text.InputType;
import android.view.*;
import android.widget.*;

/** Small helpers that give the screens the same look as the iPhone app. */
final class Ui {
    static final int PURPLE = 0xFF8C5CF5, CYAN = 0xFF21C7DE, CARD = 0x18FFFFFF, GREY = 0xFFA8A5B8,
            GREEN = 0xFF4CD964, RED = 0xFFFF5A52, ORANGE = 0xFFFFA630;

    static int dp(Context c, int value) {
        return (int) (value * c.getResources().getDisplayMetrics().density + 0.5f);
    }

    static LinearLayout column(Context c) {
        LinearLayout l = new LinearLayout(c);
        l.setOrientation(LinearLayout.VERTICAL);
        return l;
    }

    static <T extends View> T add(LinearLayout parent, T child) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(-1, -2);
        p.setMargins(0, dp(parent.getContext(), 6), 0, dp(parent.getContext(), 6));
        parent.addView(child, p);
        return child;
    }

    static LinearLayout card(LinearLayout parent) {
        LinearLayout l = column(parent.getContext());
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(CARD);
        shape.setCornerRadius(dp(parent.getContext(), 14));
        l.setBackground(shape);
        int pad = dp(parent.getContext(), 14);
        l.setPadding(pad, pad / 2, pad, pad / 2);
        return add(parent, l);
    }

    static TextView text(LinearLayout parent, String value, int size, int color) {
        TextView t = new TextView(parent.getContext());
        t.setText(value);
        t.setTextSize(size);
        t.setTextColor(color);
        t.setTextAlignment(View.TEXT_ALIGNMENT_VIEW_START);
        return add(parent, t);
    }

    static TextView center(LinearLayout parent, String value, int size, int color) {
        TextView t = text(parent, value, size, color);
        t.setTextAlignment(View.TEXT_ALIGNMENT_CENTER);
        return t;
    }

    static Button big(LinearLayout parent, String value, final Runnable action) {
        Button b = new Button(parent.getContext());
        b.setText(value);
        b.setAllCaps(false);
        b.setTextSize(16);
        b.setTextColor(Color.WHITE);
        GradientDrawable shape = new GradientDrawable(GradientDrawable.Orientation.TL_BR, new int[]{PURPLE, CYAN});
        shape.setCornerRadius(dp(parent.getContext(), 14));
        b.setBackground(shape);
        b.setOnClickListener(click(action));
        return add(parent, b);
    }

    static TextView link(LinearLayout parent, String value, final Runnable action) {
        TextView t = text(parent, value, 16, PURPLE);
        int pad = dp(parent.getContext(), 8);
        t.setPadding(0, pad, 0, pad);
        t.setOnClickListener(click(action));
        return t;
    }

    static View.OnClickListener click(final Runnable action) {
        return new View.OnClickListener() {
            public void onClick(View v) { action.run(); }
        };
    }

    static void enable(View v, boolean enabled) {
        v.setEnabled(enabled);
        v.setAlpha(enabled ? 1f : 0.4f);
    }

    static EditText field(LinearLayout parent, String hint, String value, int type) {
        EditText e = new EditText(parent.getContext());
        e.setHint(hint);
        e.setText(value);
        e.setSingleLine(true);
        e.setInputType(InputType.TYPE_CLASS_TEXT | type);
        e.setTextColor(Color.WHITE);
        e.setHintTextColor(GREY);
        return add(parent, e);
    }
}
