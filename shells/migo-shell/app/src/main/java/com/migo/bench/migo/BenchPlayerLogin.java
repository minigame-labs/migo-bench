package com.migo.bench.migo;

import android.content.Context;
import android.content.SharedPreferences;

import com.migo.runtime.GameSession;
import com.migo.runtime.callback.AuthHandler;

import java.util.UUID;

/**
 * A signed-in player for a game whose bundle says it signs one in before it starts: {@code assets/<game>/player-login},
 * which the conformance suite's build script puts there and its desktop runner answers with the player's {@code
 * --anonymous-login}. Without an account system behind it, {@code login} fails, and a game that passes no {@code fail}
 * waits on a black screen for good. {@code login} answers an id that stays the same for the game on this install and
 * {@code checkSession} holds; there is no profile to give, so the rest stays unsupported. A benchmark game carries no
 * such file and gets no account system.
 */
final class BenchPlayerLogin implements AuthHandler {

    private final SharedPreferences players;
    private final String asset;

    private BenchPlayerLogin(Context context, String asset) {
        this.players = context.getSharedPreferences("bench-players", Context.MODE_PRIVATE);
        this.asset = asset;
    }

    static void apply(Context context, String asset, GameSession session) {
        if (BenchAssets.readOptional(context, asset + "/player-login") != null) {
            session.setAuthHandler(new BenchPlayerLogin(context, asset));
        }
    }

    @Override
    public synchronized void login(int timeoutMs, LoginCallback callback) {
        String id = players.getString(asset, null);
        if (id == null) {
            id = UUID.randomUUID().toString();
            players.edit().putString(asset, id).apply();
        }
        callback.onSuccess(id);
    }

    @Override
    public void checkSession(CheckSessionCallback callback) {
        callback.onSuccess();
    }
}
