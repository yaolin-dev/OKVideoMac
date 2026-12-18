package com.github.catvod.net;

import java.net.Authenticator;
import java.net.PasswordAuthentication;
import java.util.Objects;

public class ProxyAuthenticator extends Authenticator {

    private final OkProxySelector selector;

    public ProxyAuthenticator(OkProxySelector selector) {
        this.selector = selector;
    }

    @Override
    protected PasswordAuthentication getPasswordAuthentication() {
        String protocol = getRequestingProtocol();
        if (protocol == null || !protocol.regionMatches(true, 0, "SOCKS", 0, 5)) return null;
        String userInfo = findUserInfo(getRequestingHost());
        if (userInfo == null) return null;
        int index = userInfo.indexOf(':');
        return index < 0 ? new PasswordAuthentication(userInfo, new char[0])
                : new PasswordAuthentication(userInfo.substring(0, index), userInfo.substring(index + 1).toCharArray());
    }

    private String findUserInfo(String proxyHost) {
        if (proxyHost == null) return null;
        return selector.getProxy().stream().map(item -> item.getUserInfo(proxyHost, "socks", getRequestingPort())).filter(Objects::nonNull).findFirst().orElse(null);
    }
}
